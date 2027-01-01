## 1. Infrastructure

This specification depends on the Infra Standard.
[\[INFRA\]](#biblio-infra "Infra Standard")

## 2. Introduction

This section is non-normative

### 2.1. Use cases

#### 2.1.1. Web text references

The core use case for text fragments is to allow URLs to serve as an
exact text reference across the web. For example, Wikipedia references
could link to the exact text they are quoting from a page. Similarly,
search engines can serve URLs that direct the user to the answer they
are looking for in the page rather than linking to the top of the page.

#### 2.1.2. User sharing

With text directives, browsers may implement an option to \'Copy URL to
here\' when the user opens the context menu on a text selection. The
browser can then generate a URL with the text selection appropriately
specified, and the recipient of the URL will have the specified text
conveniently indicated. Without text fragments, if a user wants to share
a passage of text from a page, they would likely just copy and paste the
passage, in which case the receiver loses the context of the page.

### 2.2. Link Lifetime

This specification attempts to maximize the useful lifetime of text
directive links, for example, by using the actual text content as the
URL payload, and allowing a fallback element-id fragment. However, pages
on the web often update and change their content. As such, links like
this may \"rot\" in that the text content they point to no longer exists
on the destination page.

Text directive links can be useful despite this problem. In user sharing
use cases, the link is often transient, intended to be used only within
a short time of sending. For longer duration use cases, such as
references and web page links, text directives are still valuable since
they degrade gracefully into an ordinary link. Additionally, the
presence of a stale text directive can be useful information to surface
to a user, to help them understand the link creator's original intent
and that the page content may have changed since the link was created.

See [§ 4 Generating Text Fragment
Directives](#generating-text-fragment-directives) for best practices on
how to create robust text directive links.

## 3. Description

### 3.1. Indication

This section is non-normative

This specification intentionally doesn't define what actions a user
agent takes to \"indicate\" a text match. There are different
experiences and trade-offs a user agent could make. Some examples of
possible actions:

- Providing visual emphasis or highlight of the text passage

- Automatically scrolling the passage into view when the page is
 navigated

- Activating a UA's find-in-page feature on the text passage

- Providing a \"Click to scroll to text passage\" notification

- Providing a notification when the text passage isn't found in the page

The choice of action can have implications for user security and
privacy. See the [§ 3.5 Security and Privacy](#security-and-privacy)
section for details.

### 3.2. Syntax

This section is non-normative

A [text directive](#text-directive) is specified in the [fragment
directive](#fragment-directive) (see [§ 3.3 The Fragment
Directive](#the-fragment-directive)) with the following format:

 #:~:text=[prefix-,]start[,end][,-suffix]
 context |--match--| context

*(Square brackets indicate an optional parameter)*

The text parameters are percent-decoded before matching. Dash (-),
ampersand (&), and comma (,) characters in text parameters are
percent-encoded to avoid being interpreted as part of the text directive
syntax.

The only required parameter is `start`. If only `start` is specified,
the first instance of this exact text string is the target text.

`#:~:text=an%20example%20text%20fragment` indicates that the exact text
\"an example text fragment\" is the target text.

If the `end` parameter is also specified, then the text directive refers
to a range of text in the page. The target text range is the text range
starting at the first instance of `start`, until the first instance of
`end` that appears after `start`. This is equivalent to specifying the
entire text range in the `start` parameter, but allows the URL to avoid
being bloated with a long text directive.

`#:~:text=an%20example,text%20fragment` indicates that the first
instance of \"an example\" until the following first instance of \"text
fragment\" is the target text.

#### 3.2.1. Context Terms

This section is non-normative

The other two optional parameters are context terms. They are specified
by the dash (-) character succeeding the prefix and preceding the
suffix, to differentiate them from the `start` and `end` parameters, as
any combination of optional parameters can be specified.

Context terms are used to disambiguate the target text fragment. The
context terms can specify the text immediately before (prefix) and
immediately after (suffix) the text fragment, allowing for whitespace.

While a match succeeds only if the context terms surround the target
text fragment, any amount of whitespace is allowed between context terms
and the text fragment. This allows context terms to cross element
boundaries, for example if the target text fragment is at the beginning
of a paragraph and needs disambiguation by the previous element's text
as a prefix.

The context terms are not part of the targeted text fragment and are not
visually indicated.

`#:~:text=this%20is-,an%20example,-text%20fragment` would match to \"an
example\" in \"this is an example text fragment\", but not match to \"an
example\" in \"here is an example text\".

#### 3.2.2. BiDi Considerations

This section is non-normative

See [Unicode Bidirectional Algorithm
basics](https://www.w3.org/International/articles/inline-bidi-markup/uba-basics.en)
for a good overview of how Bidirectional text works.

Since URL strings are ASCII encoded, they provide no built-in support
for bi-directional text. However, the content that we wish to target on
a page can be LTR (left-to-right), RTL (right-to-left) or both
(Bidirectional/BiDi). This section provides an intuitive description the
behavior implicitly described by the normative sections further in this
spec.

The characters of each term in the text fragment are in *logical order*,
that is, the order in which a native reader would read them in (and also
the order in which characters are stored in memory).

Similarly, the `prefix` and `start` terms identify text coming before
another term in logical order, while `suffix` and `end` follow other
terms in logical order.

 user agents can visually render URLs in a manner
friendlier to a native reader, for example, by converting the displayed
string to Unicode. However, the string representation of a URL remains
plain ASCII characters.

Suppose we want to select the text
`مِصر‎`{lang="ar"} (Egypt, in Arabic), that's preceeded by
`البحرين‎`{lang="ar"} (Bahrain, in Arabic). We would first percent encode
each term:

`مِصر‎`{lang="ar"} becomes \"%D9%85%D8%B5%D8%B1\" (Note: UTF-8 character
\[0xD9,0x85\] is the first (right-most) character of the Arabic word.)

`البحرين‎`{lang="ar"} becomes
\"%D8%A7%D9%84%D8%A8%D8%AD%D8%B1%D9%8A%D9%86\"

The text fragment would then become:

` :~:text=%D8%A7%D9%84%D8%A8%D8%AD%D8%B1%D9%8A%D9%86-,%D9%85%D8%B5%D8%B1 `

When displayed in a browser's address bar, the browser can visually
render the text in its natural RTL direction, appearing to the user:

` :~:text=`[`البحرين`]{lang="ar"}`-,`[`مِصر`]{lang="ar"}` `

### 3.3. The Fragment Directive

To avoid compatibility issues with usage of existing URL fragments, this
spec introduces the concept of a [fragment
directive]. It is the portion of the URL
[fragment](https://url.spec.whatwg.org/#concept-url-fragment) that follows the [fragment directive
delimiter](#fragment-directive-delimiter) and may be null if the delimiter does not appear in the
fragment.

The [fragment directive delimiter] is the string \":\~:\", that is
the three consecutive code points U+003A (:), U+007E (\~), U+003A (:).

The [fragment
directive](#fragment-directive) is part of the URL fragment. This means it always
appears after a U+0023 (#) code point in a URL.

To add a [fragment
directive](#fragment-directive) to a URL like https://example.com, a fragment is first
appended to the URL: https://example.com#:\~:text=foo.

The fragment directive is parsed and processed into individual
[directives],
which are instructions to the user agent to perform some action.
Multiple directives may appear in the fragment directive.

The only directive introduced in this spec is the text directive but
others could be added in the future.

`https://example.com#:~:text=foo&text=bar&unknownDirective`

Contains 2 text directives and one unknown directive.

To prevent impacting page operation, it is stripped from
script-accessible APIs to prevent interaction with author script. This
also ensures future directives can be added without web compatibility
risk.

#### 3.3.1. Extracting the fragment directive

This section describes the mechanism by which the fragment directive is
hidden from script and how it fits into [HTML § 7.4 Navigation and
session
history](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigation-and-session-history).

The summarized changes in this section:

- Session history entries now include a new \"directive state\" item

- All new entries are created with a directive state with an empty
 value. If the new URL includes a fragment directive it will be written
 to the state's value (otherwise it remains null).

- Any time a URL potentially including a fragment directive is written
 to a session history entry, extract the fragment directive from the
 URL and store it in a directive state item of the entry. There are
 four such points where a URL can potentially include a directive:

 - In the \"navigate\" steps for typical cross-document navigations

 - In the \"navigate to a fragment\" steps for fragment based
 same-document navigations

 - In the \"URL and history update steps\" for synchronous updates such
 as pushState/replaceState.

 - In the \"create navigation params by fetching\" steps for URLs
 coming from a redirect.

- Same-document navigations that change only the fragment, and the new
 URL doesn't specify a directive, will create an entry whose directive
 state refers to the previous entry's directive state.

In [HTML § 7.4.1 Session
history](https://html.spec.whatwg.org/multipage/browsing-the-web.html#session-history-infrastructure),
define [directive state](#directive-state):

> **Monkeypatching [HTML § 7.4.1 Session
> history](https://html.spec.whatwg.org/multipage/browsing-the-web.html#session-history-infrastructure):**
>
> [directive state] holds the value of the [fragment
> directive](#fragment-directive) at the time the session history entry was created and
> is used to invoke directives, such as text highlighting, whenever the
> entry is traversed. It has:
>
> - [value], the [fragment
> directive](#fragment-directive) [ASCII
> string](https://infra.spec.whatwg.org/#ascii-string) or null, initially null.
>
> A [directive state](#directive-state) may be shared by multiple session history entries.
>
> :::
> The fragment directive is removed from the URL before the URL is set
> to the session history entry. It is instead stored in the directive
> state. This prevents it from being visible to script APIs so that a
> directive can be specified without interfering with a page's
> operation.
>
> The fragment directive is stored in the directive state object, rather
> than a raw string, since the same directive state can be shared across
> multiple contiguous session history entries. On a traversal, the
> directive is only processed (i.e. search text and highlight) if the
> directive state has changed between two entries.
> :::

To the definition of [session history
entry](https://html.spec.whatwg.org/multipage/browsing-the-web.html#session-history-entry),
add:

> **Monkeypatching [HTML § 7.4.1.1 Session history
> entries](https://html.spec.whatwg.org/multipage/browsing-the-web.html#session-history-entries):**
>
> ::: monkeypatch
> A session history entry is a struct with the following items:
>
> - \...
>
> - persisted user state, which is implementation-defined, initially
> null
>
> - [[directive state], a [directive
> state](#directive-state),
> initially a new [directive
> state](#directive-state)]
> :::

Add a helper algorithm for removing and returning a fragment directive
string from a
[URL](https://url.spec.whatwg.org/#concept-url):

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> :::
> This algorithm makes a URL's fragment end at the [fragment directive
> delimiter](#fragment-directive-delimiter). The returned [fragment
> directive](#fragment-directive) includes all characters that follow the delimiter but
> does not include the delimiter.
> :::
>
> :::
> (#issue-f4a5d96b) TODO: If a URL's fragment ends with
> \':\~:\' (i.e. empty directive), this will return null which is
> treated as the URL not specifying an explicit directive (and avoids
> clobbering an existing one. But maybe in this case we should return
> the empty string? That way a page can explicitly clear
> directives/highlights by navigating/pushState to \'#:\~:\'.
> :::
>
> To [remove the fragment directive] from a
> [URL](https://url.spec.whatwg.org/#concept-url) `url`, run these steps:
>
> 1. Let `raw fragment` be equal to `url`'s
> [fragment](https://url.spec.whatwg.org/#concept-url-fragment).
>
> 2. Let `fragment directive` be null.
>
> 3. If `raw fragment` is non-null and contains the
> [fragment directive
> delimiter](#fragment-directive-delimiter) as a substring:
>
> 1. Let `position` be the [position
> variable](https://infra.spec.whatwg.org/#string-position-variable) pointing to the first code point of the first
> instance, if one exists, of the [fragment directive
> delimiter](#fragment-directive-delimiter) in `raw fragment`, or past the end
> of `raw fragment` otherwise.
>
> 2. Let `new fragment` be the [code point substring by
> positions](https://infra.spec.whatwg.org/#code-point-substring-by-positions) of `raw fragment` from the start
> of `raw fragment` to `position`.
>
> 3. Advance `position` by the [code point
> length](https://infra.spec.whatwg.org/#string-code-point-length) of the [fragment directive
> delimiter](#fragment-directive-delimiter).
>
> 4. If `position` does not point past the end of
> `raw fragment`:
>
> 1. Set `fragment directive` to the [code point
> substring to the end of the
> string](https://infra.spec.whatwg.org/#code-point-substring-to-the-end-of-the-string) `raw fragment` starting from
> `position`
>
> 5. Set `url`'s
> [fragment](https://url.spec.whatwg.org/#concept-url-fragment) to `new fragment`.
>
> 4. Return `fragment directive`.
>
> :::
> (#example-775c8cc2)
> `https://example.org/#test:~:text=foo` will be parsed such that the
> fragment is the string \"test\" and the [fragment
> directive](#fragment-directive) is the string \"text=foo\".
> :::

The next four monkeypatches modify the creation of a session history
entry, where the URL might contain a fragment directive, to remove the
fragment directive and store it in the [directive
state](#directive-state).

In the definition of
[navigate](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigate):

> **Monkeypatching [HTML § 7.4.2.2 Beginning
> navigation](https://html.spec.whatwg.org/multipage/browsing-the-web.html#beginning-navigation):**
>
> ::: monkeypatch
> To navigate a navigable navigable to a URL `url`\...:
>
> 1. \...
>
> 2. Set navigable's ongoing navigation to navigationId.
>
> 3. If url's scheme is \"javascript\", then\...
>
> 4. In parallel, run these steps:
>
> 1. \...
>
> 2. If url is about:blank, then set documentState's origin to
> documentState's initiator origin.
>
> 3. Otherwise, if url is about:srcdoc, then set documentState's
> origin to navigable's parent's active document's origin.
>
> 4. ~~Let historyEntry be a new session history entry, with its
> URL set to url and its document state set to documentState.~~
>
> 5. [Let `fragment directive` be the result of running
> [remove the fragment
> directive](#remove-the-fragment-directive) on `url`.]
>
> 6. [Let `directive state` be a new [directive
> state](#directive-state) with
> [value](#directive-state-value) set to
> `fragment directive`.]
>
> 7. [Let historyEntry be a new session history entry, with its URL
> set to `url`, its document state set to
> documentState, and its [directive
> state](#she-directive-state) set to `directive state`.]
>
> 8. Let navigationParams be null.
>
> 9. \...
> :::

In the definition of [navigate to a
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigate-fragid):

> **Monkeypatching [HTML § 7.4.2.3.3 Fragment
> navigations](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-fragid):**
>
> ::: monkeypatch
> To navigate to a fragment given navigable `navigable`,
> \...:
>
> 1. [Let `directive state` be navigable's active session
> history entry's [directive
> state](#she-directive-state).]
>
> 2. [Let `fragment directive` be the result of running
> [remove the fragment
> directive](#remove-the-fragment-directive) on `url`.]
>
> 3. [If `fragment directive` is not null:]
>
> :::
> Otherwise, when only the fragment has changed and it did not
> specify a directive, the active entry's directive state is reused.
> This prevents a fragment change from clobbering highlights.
> :::
>
> 1. [Let `directive state` be a new [directive
> state](#directive-state) with
> [value](#directive-state-value) set to
> `fragment directive`.]
>
> 4. Let historyEntry be a new session history entry, with
>
> - URL url
>
> - document state navigable's active session history entry's
> document state
>
> - scroll restoration mode navigable's active session history
> entry's scroll restoration mode
>
> - [[directive
> state](#she-directive-state) `directive state`]
>
> 5. Let entryToReplace be navigable's active session history entry if
> historyHandling is \"replace\", otherwise null.
>
> 6. \...
> :::

In the definition of [URL and history update
steps](https://html.spec.whatwg.org/multipage/browsing-the-web.html#url-and-history-update-steps):

> **Monkeypatching [HTML § 7.4.4 Non-fragment synchronous
> \"navigations\"](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigate-non-frag-sync):**
>
> ::: monkeypatch
> The URL and history update steps, given a Document
> `document`, \...:
>
> 1. Let `navigable` be `document`'s node
> navigable.
>
> 2. Let `activeEntry` be `navigable`'s active
> session history entry.
>
> 3. [Let `fragment directive` be the result of running
> [remove the fragment
> directive](#remove-the-fragment-directive) on `newUrl`.]
>
> 4. Let `historyEntry` be a new session history entry, with
>
> - URL `newUrl`
>
> - \...
>
> - [[directive
> state](#she-directive-state) `activeEntry`'s [directive
> state](#she-directive-state)]
>
> 5. If `document`'s is initial about:blank is true, then
> set historyHandling to \"replace\".
>
> 6. If historyHandling is \"push\", then:
>
> 1. Increment document's history object's index.
>
> 2. Set document's history object's length to its index + 1.
>
> 3. [If `newUrl` does not equal
> `activeEntry`'s URL with exclude fragments set to
> true OR `fragment directive` is not null,
> then:]
>
> :::
> Otherwise, when only the fragment has changed and it did not
> specify a directive, the active entry's directive state is
> reused. This prevents a fragment change from clobbering
> highlights.
> :::
>
> 1. [Let `historyEntry`'s [directive
> state](#she-directive-state) be a new [directive
> state](#directive-state) with
> [value](#directive-state-value) set to
> `fragment directive`.]
>
> 7. [Otherwise, if `fragment directive` is not null, set
> `historyEntry`'s [directive
> state](#she-directive-state)\'s
> [value](#directive-state-value) to `fragment directive`.]
>
> 8. If serializedData is not null, then restore the history object
> state given document and newEntry.
> :::

In the definition of [create navigation params by
fetching](https://html.spec.whatwg.org/multipage/browsing-the-web.html#create-navigation-params-by-fetching):

> **Monkeypatching [HTML § 7.4.5 Populating a session history
> entry](https://html.spec.whatwg.org/multipage/browsing-the-web.html#populating-a-session-history-entry):**
>
> ::: monkeypatch
> To create navigation params by fetching given a session history entry
> `entry`, \...:
>
> 1. Assert: this is running in parallel.
>
> 2. \...
>
> 3. Let currentURL be request's current URL.
>
> 4. Let commitEarlyHints be null.
>
> 5. While true:
>
> 1. If request's reserved client is not null and currentURL's
> origin is not the same as request's reserved client's creation
> URL's origin, then:
>
> 2. \...
>
> 3. Set currentURL to `locationURL`.
>
> 4. [Let `fragment directive` be the result of running
> [remove the fragment
> directive](#remove-the-fragment-directive) on `locationURL`.]
>
> 5. ~~Set `entry`'s URL to currentURL.~~
>
> 6. [Set `entry`'s URL to
> `locationURL`.]
>
> 7. [Set `entry`'s [directive
> state](#she-directive-state)\'s
> [value](#directive-state-value) to `fragment directive`.]
>
> 8. If `locationURL` is a URL whose scheme is not a
> fetch scheme, then return a new non-fetch scheme navigation
> params, with initiator origin request's current URL's origin
>
> 9. \...
> :::

Since a Document is populated from a history entry, its
[URL](https://dom.spec.whatwg.org/#concept-document-url) will not include the fragment directive. Similarly,
since a window's
[`Location`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#location) object is a representation of the
[URL](https://url.spec.whatwg.org/#concept-url) of the [active
document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document), all getters on it will show a
fragment-directive-stripped version of the URL.

Additionally, since the
[`HashChangeEvent`](https://html.spec.whatwg.org/multipage/nav-history-apis.html#hashchangeevent) is [fired in response to a changed
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#updating-the-document)
between URLs of session history entries, `hashchange` will not be fired
if a navigation or traversal changes only the fragment directive.

Some examples are provided to help clarify various edge cases.

window.location = "https://example.com#page1:~:hello";
 console.log(window.location.href); // 'https://example.com#page1'
 console.log(window.location.hash); // '#page1'

The initial navigation created a new session history entry. The entry's
URL is stripped of the fragment directive:
\"https://example.com#page1\". The entry's directive state value is set
to \"hello\". Since the document is populated from the entry, web APIs
don't include the fragment directive in URLs.

 location.hash = "page2";
 console.log(location.href); // 'https://example.com#page2'

A same document navigation changed only the fragment. This adds a new
session history entry in the [navigate to a
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigate-fragid)
steps. However, since only the fragment changed, the new entry's
directive state points to the same state as the first entry, with a
value of \"bar\".

 onhashchange = () => console.assert(false, "hashchange doesn’t fire.");
 location.hash = "page2:~:world";
 console.log(location.href); // 'https://example.com#page2'
 onhashchange = null;

A same document navigation changes only the fragment but includes a
fragment directive. Since an explicit directive was provided, the new
entry includes its own directive state with a value of \"fizz\".

The hashchange event is not fired since the page-visible fragment is
unchanged; only the fragment directive changed. This is because the
comparison for hashchange is done on the URLs in the session history
entries, where the fragment directive has been removed.

 history.pushState("", "", "page3");
 console.log(location.href); // 'https://example.com/page3'

pushState creates a new session history entry for the same document.
However, since the non-fragment URL has changed, this entry has its own
directive state with value currently null.

In other cases where a URL is not set
to a session history entry, there is no fragment directive stripping.

For URL objects:

 let url = new URL('https://example.com#foo:~:bar');
 console.log(url.href); // 'https://example.com#foo:~:bar'
 console.log(url.hash); // '#foo:~:bar'

 document.url = url;
 console.log(document.url.href); // 'https://example.com#foo:~:bar'
 console.log(document.url.hash); // '#foo:~:bar'

The `<a>` or `<area>` elements:

 <a id='anchor' href="https://example.com#foo:~:bar">Anchor</a>
 <script>
 console.log(anchor.href); // 'https://example.com#foo:~:bar'
 console.log(anchor.hash); // '#foo:~:bar'
 </script>

#### 3.3.2. Applying directives to a document

The section above described how the [fragment
directive](#fragment-directive) is separated from the URL and stored in a session
history entry.

This section defines how and when navigations and traversals make use of
history entry's [directive
state](#she-directive-state) to apply the directives associated with a session
history entry to a
[Document](https://dom.spec.whatwg.org/#concept-document).

> **Monkeypatching [DOM § 4.5 Interface
> Document](https://dom.spec.whatwg.org/#interface-document):**
>
> Each document has an associated [pending text
> directives] which is either null or
> an [list](https://infra.spec.whatwg.org/#list) of [text
> directives](#text-directive). It is initially null.

In the definition of [update document for history step
application](https://html.spec.whatwg.org/multipage/browsing-the-web.html#update-document-for-history-step-application):

> **Monkeypatching [HTML § 7.4.6.2 Updating the
> document](https://html.spec.whatwg.org/multipage/browsing-the-web.html#updating-the-document):**
>
> ::: monkeypatch
> To update document for history step application given a Document
> `document`, a session history entry `entry`,\...
>
> 1. \...
>
> 2. Set `document`'s history object's length to
> scriptHistoryLength
>
> 3. If `documentsEntryChanged` is true, then:
>
> 1. Let `oldURL` be `document`'s latest
> entry's URL.
>
> 2. ::: diff
> If `document`'s latest entry's [directive
> state](#she-directive-state) is not `entry`'s [directive
> state](#she-directive-state) then:
> 1. Let `fragment directive` be
> `entry`'s [directive
> state](#she-directive-state)\'s
> [value](#directive-state-value).
>
> 2. Set `document`'s [pending text
> directives](#document-pending-text-directives) to the result of
> [parsing](#parse-the-fragment-directive) `fragment directive`.
> :::
>
> 4. Set `document`'s latest entry to `entry`
>
> 5. \...
> :::

#### 3.3.3. Fragment directive grammar

 This section is non-normative.

 This grammar is provided as a convenient reference;
however, the rules and steps for parsing are specified imperatively in
the [§ 3.4 Text Directives](#text-directives) section. Where this
grammar differs in behavior from the steps of that section, the steps
there are to be taken as the authoritative source of truth.

The
[FragmentDirective](#fragmentdirectiveproduction) can contain multiple directives split by the \"&\"
character. Currently this means we allow multiple text directives to
enable multiple indicated strings in the page, but this also allows for
future directive types to be added and combined. For extensibility, we
do not fail to parse if an unknown directive is in the &-separated list
of directives.

A [string](https://infra.spec.whatwg.org/#string) is a valid fragment directive if it matches the EBNF
(Extended Backus-Naur Form) production:

[`FragmentDirective`] `::=`
: `(`[`TextDirective`](#textdirective)` | `[`UnknownDirective`](#unknowndirective)`) ("&" `[`FragmentDirective`](#fragmentdirectiveproduction)`)?`

[`TextDirective`] `::=`
: `"text="`[`CharacterString`](#characterstring)

[`UnknownDirective`] `::=`
: [`CharacterString`](#characterstring)` - `[`TextDirective`](#textdirective)

[`CharacterString`] `::=`
: `(`[`ExplicitChar`](#explicitchar)` | `[`PercentEncodedByte`](#percentencodedbyte)`)*`

[`ExplicitChar`] `::=`
: `[a-zA-Z0-9] | "!" | "$" | "'" | "(" | ")" | "*" | "+" | "." | "/" | ":" | ";" | "=" | "?" | "@" | "_" | "~" | "," | "-"`
 :::
 An [ExplicitChar](#explicitchar) may be any [URL code
 point](https://url.spec.whatwg.org/#url-code-points) other than \"&\".
 :::

A [TextDirective](#textdirective) is considered valid if it matches the following
production:

[`ValidTextDirective`] `::=`
: `"text=" `[`TextDirectiveParameters`](#textdirectiveparameters)

[`TextDirectiveParameters`] `::=`
: ` (`[`TextDirectivePrefix`](#textdirectiveprefix)` ",")? `[`TextDirectiveString`](#textdirectivestring)` ("," `[`TextDirectiveString`](#textdirectivestring)`)? ("," `[`TextDirectiveSuffix`](#textdirectivesuffix)`)? `

[`TextDirectivePrefix`] `::=`
: [`TextDirectiveString`](#textdirectivestring)`"-"`

[`TextDirectiveSuffix`] `::=`
: `"-"`[`TextDirectiveString`](#textdirectivestring)

[`TextDirectiveString`] `::=`
: `(`[`TextDirectiveExplicitChar`](#textdirectiveexplicitchar)` | `[`PercentEncodedByte`](#percentencodedbyte)`)+`

[`TextDirectiveExplicitChar`] `::=`
: ` [a-zA-Z0-9] | "!" | "$" | "'" | "(" | ")" | "*" | "+" | "." | "/" | ":" | ";" | "=" | "?" | "@" | "_" | "~" `
 :::
 A
 [TextDirectiveExplicitChar](#textdirectiveexplicitchar) is any [URL code
 point](https://url.spec.whatwg.org/#url-code-points) that is not explicitly used in the
 [FragmentDirective](#fragmentdirectiveproduction) or
 [ValidTextDirective](#validtextdirective) syntax, that is \"&\", \"-\", and \",\". If a text
 fragment refers to a \"&\", \"-\", or \",\" character in the
 document, it will be percent-encoded in the fragment.
 :::

[`PercentEncodedByte`] `::=`
: `"%" [a-zA-Z0-9][a-zA-Z0-9]`

### 3.4. Text Directives

A [text directive] is a kind of [directive](#directives) representing a range of text to be indicated to the
user. It is a
[struct](https://infra.spec.whatwg.org/#struct) that consists of four strings:
[start], [end],
[prefix], and
[suffix].
[start](#text-directive-start) is required to be non-null. The other three items may
be set to null, indicating they weren't provided. The empty string is
not a valid value for any of these items.

See [§ 3.2 Syntax](#syntax) for the what each of these components means
and how they're used.

To [percent-decode a text directive
term] given an input
[string](https://infra.spec.whatwg.org/#string) `term`:

1. If `term` is null, return null.

2. [Assert](https://infra.spec.whatwg.org/#assert): `term` is an [ASCII
 string](https://infra.spec.whatwg.org/#ascii-string).

3. Let `decoded bytes` be the result of
 [percent-decoding](https://url.spec.whatwg.org/#string-percent-decode) `term`.

4. Return the result of running [UTF-8 decode without
 BOM](https://encoding.spec.whatwg.org/#utf-8-decode-without-bom) on `decoded bytes`.

To [parse a text directive], on an
[string](https://infra.spec.whatwg.org/#string) `text directive value`, run these steps:

This algorithm takes a single text directive value string as input (e.g.
\"prefix-,foo,bar\") and attempts to parse the string into the
components of the directive (e.g. (\"prefix\", \"foo\", \"bar\", null)).
See [§ 3.2 Syntax](#syntax) for the what each of these components means
and how they're used.

Returns null if the input is invalid. Otherwise, returns a [text
directive](#text-directive).

1. Let `prefix`, `suffix`, `start`,
 `end`, each be null.

2. [Assert](https://infra.spec.whatwg.org/#assert): `text directive value` is an [ASCII
 string](https://infra.spec.whatwg.org/#ascii-string) with no code points in the [fragment percent-encode
 set](https://url.spec.whatwg.org/#fragment-percent-encode-set) and no instances of U+0026 (&).

3. Let `tokens` be a
 [list](https://infra.spec.whatwg.org/#list) of
 [strings](https://infra.spec.whatwg.org/#string) that result from [strictly
 splitting](https://infra.spec.whatwg.org/#strictly-split) `text directive value` on U+002C (,).

4. If `tokens` has
 [size](https://infra.spec.whatwg.org/#list-size) less than 1 or greater than 4, return null.

5. If the first item of `tokens` [ends
 with](https://infra.spec.whatwg.org/#string-ends-with) U+002D (-):

 1. Set `prefix` to the
 [substring](https://infra.spec.whatwg.org/#code-point-substring) of `tokens`\[0\] from 0 with length
 `tokens`\[0\]\'s
 [length](https://infra.spec.whatwg.org/#string-code-point-length) - 1.

 2. Remove the first item of `tokens`.

 3. If `prefix` is the empty string or contains any
 instances of U+002D (-), return null.

 4. If `tokens` is
 [empty](https://infra.spec.whatwg.org/#list-empty), return null.

6. If the last item of `tokens` [starts
 with](https://infra.spec.whatwg.org/#string-starts-with) U+002D (-):

 1. Set `suffix` to the
 [substring](https://infra.spec.whatwg.org/#code-point-substring-to-the-end-of-the-string) of the last item of `tokens` from 1
 to the end of the string.

 2. Remove the last item of `tokens`.

 3. If `suffix` is the empty string or contains any
 instances of U+002D (-), return null.

 4. If `tokens` is
 [empty](https://infra.spec.whatwg.org/#list-empty), return null.

7. If `tokens` has
 [size](https://infra.spec.whatwg.org/#list-size) greater than 2, return null.

8. [Assert](https://infra.spec.whatwg.org/#assert): `tokens` has
 [size](https://infra.spec.whatwg.org/#list-size) 1 or 2.

9. Set `start` to the first item in `tokens`.

10. Remove the first item in `tokens`.

11. If `start` is the empty string or contains any instances
 of U+002D (-), return null.

12. If `tokens` is not
 [empty](https://infra.spec.whatwg.org/#list-empty):

 1. Set `end` to the first item in `tokens`.

 2. If `end` is the empty string or contains any
 instances of U+002D (-), return null.

13. Return a new [text
 directive](#text-directive), with

 [prefix](#text-directive-prefix)
 : The
 [percent-decoding](#percent-decode-a-text-directive-term) of `prefix`

 [start](#text-directive-start)
 : The
 [percent-decoding](#percent-decode-a-text-directive-term) of `start`

 [end](#text-directive-end)
 : The
 [percent-decoding](#percent-decode-a-text-directive-term) of `end`

 [suffix](#text-directive-suffix)
 : The
 [percent-decoding](#percent-decode-a-text-directive-term) of `suffix`

To [parse the fragment directive], an an [ASCII
string](https://infra.spec.whatwg.org/#ascii-string) `fragment directive`, run these steps:

This algorithm takes the fragment directive string (i.e. the part that
follows \":\~:\") and returns a list of [text
directive](#text-directive)
objects parsed from that string. Can return an empty list.

1. Let `directives` be the result of [strictly
 splitting](https://infra.spec.whatwg.org/#strictly-split) `fragment directive` on U+0026 (&).

2. Let `output` be an initially empty
 [list](https://infra.spec.whatwg.org/#list) of [text
 directives](#text-directive).

3. [For
 each](https://infra.spec.whatwg.org/#list-iterate)
 [string](https://infra.spec.whatwg.org/#string) `directive` in `directives`:

 1. If `directive` does not [start
 with](https://infra.spec.whatwg.org/#string-starts-with) \"`text=`\", then
 [continue](https://infra.spec.whatwg.org/#iteration-continue).

 2. Let `text directive value` be the [code point
 substring](https://infra.spec.whatwg.org/#code-point-substring-to-the-end-of-the-string) from 5 to the end of `directive`.

 :::
 Note: this may be the empty string.
 :::

 3. Let `parsed text directive` be the result of
 [parsing](#parse-a-text-directive) `text directive value`.

 4. If `parsed text directive` is non-null,
 [append](https://infra.spec.whatwg.org/#list-append) it to `output`.

4. Return `output`.

#### 3.4.1. Invoking Text Directives

This section describes how text directives in a document's [pending text
directives](#document-pending-text-directives) are processed and invoked to cause indication of the
relevant text passages.

The summarized changes in this section:

- Modify the indicated part processing model to try processing [pending
 text
 directives](#document-pending-text-directives) into a
 [range](https://dom.spec.whatwg.org/#concept-range) that will be returned as the indicated part.

- Modify \"scrolling to a fragment\" to correctly scroll and set the
 Document's target element in the case of a
 [range](https://dom.spec.whatwg.org/#concept-range) based indicated part.

- Ensure [pending text
 directives](#document-pending-text-directives) is reset to null when the user agent has finished the
 fragment search for the current navigation/traversal.

- If the user agent finishes searching for a text directive, ensure it
 tries the regular fragment as a fallback.

In [indicated
part](https://html.spec.whatwg.org/multipage/browsing-the-web.html#the-indicated-part-of-the-document),
enable a fragment to indicate a
[range](https://dom.spec.whatwg.org/#concept-range). Make the following changes:

> **Monkeypatching [HTML § 7.4.6.3 Scrolling to a
> fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scrolling-to-a-fragment):**
>
> ::: monkeypatch
> For an HTML document `document`, the following processing
> model must be followed to determine its indicated part:
>
> 1. [Let `text directives` be the document's [pending text
> directives](#document-pending-text-directives). ]
>
> 2. [If `text directives` is non-null then:]
>
> 1. [Let `ranges` be a
> [list](https://infra.spec.whatwg.org/#list) that is the result of running the [invoke
> text
> directives](#invoke-text-directives) steps with `text directives` and
> the document.]
>
> 2. [If `ranges` is non-empty, then:]
>
> 1. [Let `firstRange` be the first item of
> `ranges`.]
>
> 2. [Visually indicate each
> [range](https://dom.spec.whatwg.org/#concept-range) in `ranges` in an
> [implementation-defined](https://infra.spec.whatwg.org/#implementation-defined) way. The indication must not be
> observable from author script. See [§ 3.7 Indicating The
> Text Match](#indicating-the-text-match).]
>
> :::
> The first
> [range](https://dom.spec.whatwg.org/#concept-range) in `ranges` is the one that
> gets scrolled into view but all ranges should be visually
> indicated to the user.
> :::
>
> 3. [Set `firstRange` as `document`'s
> indicated part, return.]
>
> 3. Let fragment be document's URL's fragment.
>
> 4. If fragment is the empty string, then return the special value top
> of the document.
>
> 5. Let potentialIndicatedElement be the result of finding a potential
> indicated element given document and fragment.
>
> 6. \...
> :::

In [scroll to the
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-the-fragment-identifier), handle an indicated part that is a
[range](https://dom.spec.whatwg.org/#concept-range) and also prevent fragment scrolling if the
force-load-at-top policy is enabled. Make the following changes:

> **Monkeypatching [HTML § 7.4.6.3 Scrolling to a
> fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scrolling-to-a-fragment):**
>
> ::: monkeypatch
> 1. If document's indicated part is null, then set document's target
> element to null.
>
> 2. Otherwise, if document's indicated part is top of the document,
> then:
>
> 1. Set document's target element to null.
>
> 2. Scroll to the beginning of the document for document.
>
> 3. Return.
>
> 3. Otherwise:
>
> 1. Assert: document's indicated part is an element [or it is a
> [range](https://dom.spec.whatwg.org/#concept-range).]
>
> 2. [Let `scrollTarget` be `document`'s
> indicated part.]
>
> 3. [Let `target` be `scrollTarget`.]
>
> 4. [If `target` is a
> [range](https://dom.spec.whatwg.org/#concept-range), then:]
>
> 1. [Set `target` to be the [first common
> ancestor](#first-common-ancestor) of `target`'s [start
> node](https://dom.spec.whatwg.org/#concept-range-start-node) and [end
> node](https://dom.spec.whatwg.org/#concept-range-end-node).]
>
> 2. [While `target` is non-null and is not an
> [element](https://dom.spec.whatwg.org/#concept-element), set `target` to
> `target`'s
> [parent](https://dom.spec.whatwg.org/#concept-tree-parent).]
>
> :::
> (#issue-424a4e25) What should be set as
> target if inside a shadow tree?
> [#190](https://github.com/WICG/scroll-to-text-fragment/issues/190)
> :::
>
> 5. [Assert: `target` is an
> [element](https://dom.spec.whatwg.org/#concept-element).]
>
> 6. Set `document`'s target element to
> `target`.
>
> 7. Run the ancestor details revealing algorithm on
> `target`.
>
> 8. Run the ancestor hidden-until-found revealing algorithm on
> `target`.
>
> :::
> (#issue-10739530) These revealing algorithms
> currently wont work well since `target` could be an
> ancestor or even the root document node. Issue
> [#89](https://github.com/WICG/scroll-to-text-fragment/issues/89)
> proposes restricting matches to `contain:style layout` blocks
> which would resolve this problem.
> :::
>
> 9. [Let `blockPosition` be \"center\" if
> `scrollTarget` is a
> [range](https://dom.spec.whatwg.org/#concept-range), \"start\" otherwise.]
>
> :::
> Scrolling to a text directive centers it in the block flow
> direction.
> :::
>
> 10. ~~Scroll `target` into view, with behavior set to
> \"auto\", block set to \"start\", and inline set to
> \"nearest\".~~
>
> 11. [[scroll a target into
> view](https://drafts.csswg.org/cssom-view-1/#scroll-a-target-into-view), with *target* set to
> `scrollTarget`, *behavior* set to \"auto\", *block*
> set to `blockPosition`, and *inline* set to
> \"nearest\".]
>
> [Implementations MAY avoid scrolling to the target if it is
> produced from a [text
> directive](#text-directive).]
>
> 12. Run the focusing steps for target, with the Document's
> viewport as the fallback target.
>
> :::
> (#issue-e253a983)Implementation note: Blink
> doesn't currently set focus for text fragments, it probably
> should? TODO: file crbug.
> :::
>
> 13. Move the sequential focus navigation starting point to target.
> :::

The next two monkeypatches ensure the user agent clears [pending text
directives](#document-pending-text-directives) when the fragment search is complete. In the case where
a text directive search finishes because parsing has stopped, it tries
one more search for a non-text directive fragment.

In the definition of [try to scroll to the
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#try-to-scroll-to-the-fragment):

> **Monkeypatching [HTML § 7.4.6.3 Scrolling to a
> fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scrolling-to-a-fragment):**
>
> ::: monkeypatch
> To try to scroll to the fragment for a Document `document`,
> perform the following steps in parallel:
>
> 1. Wait for an implementation-defined amount of time. (This is
> intended to allow the user agent to optimize the user experience
> in the face of performance concerns.)
>
> 2. Queue a global task on the navigation and traversal task source
> given document's relevant global object to run these steps:
>
> 1. ~~If document has no parser, or its parser has stopped
> parsing, or the user agent has reason to believe the user is
> no longer interested in scrolling to the fragment, then abort
> these steps.~~
>
> 2. If the user agent has reason to believe the user is no longer
> interested in scrolling to the fragment, then:
> 1. [Set [pending text
> directives](#document-pending-text-directives) to null.]
>
> 2. [Abort these steps.]
>
> 3. [If the document has no parser, or its parser has stopped
> parsing, then:]
>
> 1. [If [pending text
> directives](#document-pending-text-directives) is not null, then:]
>
> 1. [Set [pending text
> directives](#document-pending-text-directives) to null.]
>
> 2. [[Scroll to the
> fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-the-fragment-identifier) given `document`.]
>
> 2. [Abort these steps.]
>
> 4. Scroll to the fragment given document.
>
> 5. If document's indicated part is still null, then try to scroll
> to the fragment for document. [Otherwise, set [pending text
> directives](#document-pending-text-directives) to null.]
> :::

In the definition of [navigate to a
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigate-fragid):

> **Monkeypatching [HTML § 7.4.2.3.3 Fragment
> navigations](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-fragid):**
>
> ::: monkeypatch
> To navigate to a fragment given navigable `navigable`,
> \...:
>
> 1. \...
>
> 2. Update document for history step application given navigable's
> active document, historyEntry, true, scriptHistoryIndex, and
> scriptHistoryLength.
>
> 3. Scroll to the fragment given navigable's active document.
>
> 4. Set `navigable`'s active document's [pending text
> directives](#document-pending-text-directives) to null.
>
> 5. Let traversable be navigable's traversable navigable.
>
> 6. \...
> :::

Scrolling to the indicated part is only one of several things that
happens from \"scroll to the fragment\". Rename it and related
definitions:

> **Monkeypatching [HTML § 7.4.2.3.3 Fragment
> navigations](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-fragid):**
>
> Rename [HTML § 7.4.2.3.3 Fragment
> navigations](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-fragid)
> and related steps to \"indicating a fragment\" to reflect its broader
> effects.

### 3.5. Security and Privacy

#### 3.5.1. Motivation

This section is non-normative

Care must be taken when implementing [text
directive](#text-directive) so
that it cannot be used to exfiltrate information across origins. Scripts
can navigate a page to a cross-origin URL with a [text
directive](#text-directive).
If a malicious actor can determine that the text fragment was
successfully found in victim page as a result of such a navigation, they
can infer the existence of any text on the page.

The processing model in the following subsections restricts the feature
to mitigate the expected attack vectors. In summary, text directives are
restricted to:

- top level navigables (i.e. no iframes).

 - (#issue-35f490f0) This isn't strictly true, Chrome
 allows this for same-origin initiators. Need to update the spec on
 this point. [\[Issue
 #WICG/scroll-to-text-fragment#240\]](https://github.com/WICG/scroll-to-text-fragment/issues/240)

- navigations that are the result of a user action

- in cases where the navigation has a cross-origin initiator, the
 destination must be opener isolated (i.e. no references to its global
 objects in other documents)

#### 3.5.2. Scroll On Navigation

A UA may choose to automatically scroll a matched text passage into
view. This can be a convenient experience for the user but does present
some risks that implementing UAs need to be aware of.

There are known (and potentially unknown) ways a scroll on navigation
might be detectable and distinguished from natural user scrolls.

An origin embedded in an iframe in the
target page registers an IntersectionObserver and determines in the
first 500ms of page load whether a scroll has occurred. This scroll can
be indicative of whether the text fragment was successfully found on the
page.

Two users share the same network on
which traffic is visible between them. A malicious user sends the victim
a link with a text fragment to a page. The searched-for text appears
nearby to a resource located on a unique (on the page) domain. The
attacker may be able to infer the success or failure of the fragment
search based on the order of requests for DNS lookup.

An attacker sends a link to a victim,
sending them to a page that displays a private token. The attacker asks
the victim to read back the token. Using a text fragment, the attacker
gets the page to load for the victim such that warnings about keeping
the token secret are scrolled out of view.

All known cases like this rely on specific circumstances about the
target page so don't apply generally. With additional restrictions about
when the text fragment can invoke an attacker is further restricted.
Nonetheless, different UAs can come to different conclusions about
whether these risks are acceptable. UAs need to consider these factors
when determining whether to scroll as part of navigating to a text
fragment.

Conforming UAs may choose not to scroll automatically on navigation.
Such UAs may, instead, provide UI to initiate the scroll (\"click to
scroll\") or none at all. In these cases UA should provide some
indication to the user that an indicated passage exists further down on
the page.

The examples above illustrate that in specific circumstances, it can be
possible for an attacker to extract 1 bit of information about content
on the page. However, care must be taken so that such opportunities
cannot be exploited to extract arbitrary content from the page by
repeating the attack. For this reason, restrictions based on user
activation and browsing context isolation are very important and must be
implemented.

Browsing context isolation ensures that no other document can script the
target document which helps reduce the attack surface.

However, it also ensures any malicious use is difficult to hide. A
browsing context that's the only one in a group will be a top level
browsing context (i.e. a full tab/window).

If a UA does choose to scroll automatically, it must ensure no scrolling
is performed while the document is in the background (for example, in an
inactive tab). This ensures any malicious usage is visible to the user
and prevents attackers from trying to secretly automate a search in
background documents.

If a UA chooses not to scroll automatically, it must scroll a fallback
element-id into view, if provided, regardless of whether a text fragment
was matched. Not doing so would allow detecting the text fragment match
based on whether the element-id was scrolled.

#### 3.5.3. Search Timing

A naive implementation of the text search algorithm could allow
information exfiltration based on runtime duration differences between a
matching and non- matching query. If an attacker could find a way to
synchronously navigate to a [text
directive](#text-directive)-invoking URL, they would be able to determine the
existence of a text snippet by measuring how long the navigation call
takes.

The restrictions in [§ 3.5.4 Restricting the Text
Fragment](#restricting-the-text-fragment) prevent this specific case; in
particular, the no-same-document-navigation restriction. However, these
restrictions are provided as multiple layers of defence.

For this reason, the implementation *must ensure the runtime of [§ 3.6
Navigating to a Text Fragment](#navigating-to-text-fragment) steps does
not differ based on whether a match has been successfully found*.

This specification does not specify exactly how a UA achieves this as
there are multiple solutions with differing tradeoffs. For example, a UA
*may* continue to walk the tree even after a match is found in [find a
range from a text
directive](#find-a-range-from-a-text-directive). Alternatively, it *may* schedule an asynchronous task
to find and set the
[Document](https://dom.spec.whatwg.org/#concept-document)\'s indicated part.

#### 3.5.4. Restricting the Text Fragment

This section integrates with HTML navigation to restrict when an
indicated text directive will be allowed to scroll. In summary:

- Add a boolean `text directive user activation` to both Document and
 Request. This flag is set on a document when created from a user
 activated navigation and consumed if a text directive is scrolled. If
 unconsumed, it can be transfered to an outgoing navigation request.
 This implements the user-activation-through-redirects behavior
 described in the note below.

- Define a series of checks, performed on a document and the user
 involvement and initiator origin state of a navigation, to determine
 whether a text directive should be allowed to perform a scroll.

- Compute the scroll permission from \"finalize a cross document
 navigation\" and from \"navigate to a fragment steps\" and plumb it
 through to the \"scroll to the fragment\" steps where its used to
 abort a text directive scroll.

Amend the definition of a
[request](https://fetch.spec.whatwg.org/#concept-request) and of a
[Document](https://dom.spec.whatwg.org/#concept-document) to include a new boolean [text directive user
activation](#document-text-directive-user-activation) field:

> **Monkeypatching
> [\[FETCH\]](#biblio-fetch "Fetch Standard"):**
>
> A
> [request](https://fetch.spec.whatwg.org/#concept-request) has an associated boolean [text directive user
> activation], initially false.

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> Each
> [Document](https://dom.spec.whatwg.org/#concept-document) has a [text directive user
> activation], which is a boolean,
> initially false.
>
> :::
> [text directive user
> activation](#document-text-directive-user-activation) provides the necessary user gesture signal to allow a
> single activation of a text fragment. It is set to true during
> document loading only if the navigation occurred as a result of a user
> activation and is propagated across client-side redirects.
>
> If a
> [Document](https://dom.spec.whatwg.org/#concept-document)\'s [text directive user
> activation](#document-text-directive-user-activation) isn't used to activate a text fragment, it is instead
> used to set a new navigation
> [request](https://fetch.spec.whatwg.org/#concept-request)\'s [text directive user
> activation](#request-text-directive-user-activation) to true. In this way, a [text directive user
> activation](#document-text-directive-user-activation) can be propagated from one
> [Document](https://dom.spec.whatwg.org/#concept-document) to another across a navigation.
>
> Both
> [Document](https://dom.spec.whatwg.org/#concept-document)\'s [text directive user
> activation](#document-text-directive-user-activation) and
> [request](https://fetch.spec.whatwg.org/#concept-request)\'s [text directive user
> activation](#request-text-directive-user-activation) are always set to false when used, such that a single
> user activation cannot be reused to activate more than one text
> fragment.
> :::

This mechanism allows text fragments to activate through a common
redirect technique used by many popular web sites. Such sites redirect
users to their intended destination by responding with a 200 status code
containing script to set the `window.location` .

Unlike real HTTP ( `status 3xx` ) redirects, these \"client-side\"
redirects cannot propagate the fact that the navigation is the result of
a user gesture. The [text directive user
activation](#document-text-directive-user-activation) mechanism allows passing through this specifically
scoped user-activation through such navigations. This means a page is
able to programmatically navigate to a text fragment, a single time, as
if it has a user gesture. However, since this resets
`text fragment user activation`, further text fragment navigations will
not activation without a new user gesture.

The following diagram demonstrates how the flag is used to activate a
text fragment through a client-side redirect service:

![Diagram showing how a text fragment flag is set and
used](https://raw.githubusercontent.com/WICG/scroll-to-text-fragment/master/text_fragment_activation_flag.png){height="671"
style="margin-left:auto;margin-right:auto;display:block" width="745"}

See [redirects.md](redirects.md) for a more in-depth discussion.

Amend the [create navigation params by
fetching](https://html.spec.whatwg.org/multipage/browsing-the-web.html#create-navigation-params-by-fetching) steps to transfer the [active
document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document)\'s [text directive user
activation](#document-text-directive-user-activation) value into `request`'s [text directive user
activation](#request-text-directive-user-activation).

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> 1. Assert: this is running in parallel.
>
> 2. Let documentResource be entry's document state's resource.
>
> 3. Let `request` be a new request, with
>
> url
> : `entry`'s URL
>
> \...
> : \...
>
> referrer policy
> : `entry`'s document state's request referrer policy
>
> [[text directive user activation](#request-text-directive-user-activation)]
> : [`navigable`'s [active
> document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document)\'s [text directive user
> activation](#document-text-directive-user-activation)]
>
> 4. [Set `navigable`'s [active
> document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document)\'s [text directive user
> activation](#document-text-directive-user-activation) to false.]
>
> 5. If documentResource is a POST resource, then:
>
> 1. \...
> :::

Amend the definition of [navigation
params](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigation-params) to include a new field:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> [user involvement]
> : A [user navigation
> involvement](https://html.spec.whatwg.org/multipage/browsing-the-web.html#user-navigation-involvement) value.

Initialize the [user
involvement](#navigation-params-user-involvement) value everywhere a navigation params is created.
Specifically: initialize it to true in the [create navigation params by
fetching](https://html.spec.whatwg.org/multipage/browsing-the-web.html#create-navigation-params-by-fetching) case:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> To create navigation params by fetching given a session history entry
> entry, a navigable navigable, a source snapshot params
> sourceSnapshotParams, a target snapshot params targetSnapshotParams, a
> string cspNavigationType, a navigation ID-or-null navigationId, a
> NavigationTimingType navTimingType, [and a [user navigation
> involvement](https://html.spec.whatwg.org/multipage/browsing-the-web.html#user-navigation-involvement) `user involvement`], perform the
> following steps. They return a navigation params, a non-fetch scheme
> navigation params, or null.
>
> 1. Assert: this is running in parallel.
>
> 2. \...
>
> 3. Let resultPolicyContainer be the result of determining navigation
> params policy container given response's URL, entry's document
> state's history policy container, sourceSnapshotParams's source
> policy container, null, and responsePolicyContainer.
>
> 4. If navigable's container is an iframe, and response's timing allow
> passed flag is set, then set container's pending resource-timing
> start time to null.
>
> 5. Return a new navigation params, with
>
> id
> : navigationId
>
> \...
> : \...
>
> about base URL
> : entry's document state's about base URL
>
> [user involvement](#navigation-params-user-involvement)
> : `user involvement`
> :::

Amend the [create and initialize a Document
object](https://html.spec.whatwg.org/multipage/document-lifecycle.html#initialise-the-document-object)
steps to compute and store the [text directive user
activation](#document-text-directive-user-activation) flag:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> 18. Process link headers given document, navigationParams's response,
> and \"pre-media\".
>
> 19. ::: diff
> Set `document`'s [text directive user
> activation](#document-text-directive-user-activation) to true if any of the following conditions hold,
> false otherwise:
> - `navigationParams`'s [user
> involvement](#navigation-params-user-involvement) is \"`activation`\";
>
> - `navigationParams`'s [user
> involvement](#navigation-params-user-involvement) is \"`browser UI`\"; or
>
> - `navigationParams`'s
> [request](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigation-params-request)'s
> [text directive user
> activation](#request-text-directive-user-activation) is true.
>
> :::
> It's important that [text directive user
> activation](#document-text-directive-user-activation) not be copyable so that only one text fragment
> can be activated per user-activated navigation.
> :::
> :::
>
> 20. Return `document`.
> :::

A [text directive allowing MIME type] is a [MIME
type](https://mimesniff.spec.whatwg.org/#mime-type) whose
[essence](https://mimesniff.spec.whatwg.org/#mime-type-essence) is \"`text/html`\" or \"`text/plain`\".

 As noted in [scrolling to a fragment, fragment
processing is defined individually by each MIME type. As such,
the](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scrolling-to-a-fragment)
[scroll to the
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-the-fragment-identifier) steps where text directives are scrolled should only
apply to text/html media types. However, in practice, web browsers tend
to apply HTML fragment processing to other types, such as text/plain
(e.g. add an element with an id to a text/plain document, navigating to
the fragment-id causes scrolling). While this is the case, enabling text
directives in text/plain documents is useful. Other types are explicitly
disallowed to prevent the possibility of XS-Search attacks on
potentially sensitive application data (e.g. text/css, application/json,
application/javascript, etc.).

Is this valid to say in the HTML spec?

To [check if a text directive can be
scrolled]; given a
[Document](https://dom.spec.whatwg.org/#concept-document) `document`, an
[origin](https://html.spec.whatwg.org/multipage/browsers.html#concept-origin)-or-null `initiator origin`, and [user
navigation
involvement](https://html.spec.whatwg.org/multipage/browsing-the-web.html#user-navigation-involvement)-or-null `user involvement`, follow these
steps:

1. If `document`'s [pending text
 directives](#document-pending-text-directives) field is null or empty, return false.

2. Let `is user involved` be true if:
 `document`'s [text directive user
 activation](#document-text-directive-user-activation) is true, or `user involvement` is one of
 \"`activation`\" or \"`browser UI`\"; false otherwise.

3. Set `document`'s [text directive user
 activation](#document-text-directive-user-activation) to false.

4. If `document`'s [content
 type](https://dom.spec.whatwg.org/#concept-document-content-type) is not a [text directive allowing MIME
 type](#text-directive-allowing-mime-type), return false.

5. If `user involvement` is \"`browser UI`\", return true.

 :::
 If a navigation originates from browser UI, it's always ok to allow
 it since it'll be user triggered and the page/script isn't providing
 the text snippet.

 Note: The intent in this item is to distinguish cases where the
 app/page is able to control the URL from those that are fully under
 the user's control. In the former we want to prevent scrolling of
 the text fragment unless the destination is loaded in a separate
 browsing context group (so that the source cannot both control the
 text snippet and observe side-effects in the navigation). There are
 some cases where \"browser UI\" may be a grey area in this regard.
 E.g. an \"open in new window\" context menu item when right clicking
 on a link.

 See
 [sec-fetch-site](https://w3c.github.io/webappsec-fetch-metadata/#directly-user-initiated)
 in
 [\[FETCH-METADATA\]](#biblio-fetch-metadata "Fetch Metadata Request Headers")
 for a related discussion of how this applies.
 :::

6. If `is user involved` is false, return false.

7. If `document`'s [node
 navigable](https://html.spec.whatwg.org/multipage/document-sequences.html#node-navigable) has a
 [parent](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-parent), return false.

8. If `initiator origin` is non-null and
 `document`'s
 [origin](https://dom.spec.whatwg.org/#concept-document-origin) is [same
 origin](https://html.spec.whatwg.org/multipage/browsers.html#same-origin) with `initiator origin`, return true.

9. If `document`'s [browsing
 context](https://html.spec.whatwg.org/multipage/document-sequences.html#concept-document-bc)\'s
 [group](https://html.spec.whatwg.org/multipage/browsers.html#tlbc-group)\'s [browsing context
 set](https://html.spec.whatwg.org/multipage/document-sequences.html#browsing-context-set) has length 1, return true.

 :::
 i.e. Only allow navigation from a cross-origin element/script if the
 document is loaded in a noopener context. That is, a new top level
 browsing context group to which the navigator does not have script
 access and which can be placed into a separate process.
 :::

10. Otherwise, return false.

Amend (the already amended, in [§ 3.4.1 Invoking Text
Directives](#invoking-text-directives)) [scroll to the
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-the-fragment-identifier) steps to add a new parameter, a boolean
`allow text directive scroll`:

> **Monkeypatching [HTML § 7.4.6.3 Scrolling to a
> fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scrolling-to-a-fragment):**
>
> ::: monkeypatch
> To scroll to the fragment given a Document `document` [and
> boolean `allow text directive scroll`]:
>
> 1. If document's indicated part is null, then set document's target
> element to null.
>
> 2. \...
>
> 3. Otherwise:
>
> 1. Assert: document's indicated part is an element or it is a
> [range](https://dom.spec.whatwg.org/#concept-range).
>
> 2. \...
>
> 3. If `target` is a
> [range](https://dom.spec.whatwg.org/#concept-range), then:
> 1. [If `allow text directive scroll` is false,
> return.]
>
> 2. Set `target` to be the [first common
> ancestor](#first-common-ancestor) of `target`'s [start
> node](https://dom.spec.whatwg.org/#concept-range-start-node) and [end
> node](https://dom.spec.whatwg.org/#concept-range-end-node).
>
> 3. \...
> :::

Amend the [try to scroll to the
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#try-to-scroll-to-the-fragment) by adding a boolean flag
`allow text directive scroll` and replacing the steps of the
task queued in step 2:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> To try to scroll to the fragment for a Document `document`,
> [with boolean `allow text directive scroll`],
> perform the following steps in parallel:
>
> 1. Wait for an implementation-defined amount of time. (This is
> intended to allow the user agent to optimize the user experience
> in the face of performance concerns.)
>
> 2. Queue a global task on the navigation and traversal task source
> given document's relevant global object to run these steps:
>
> 1. If document has no parser, or its parser has stopped parsing,
> or the user agent has reason to believe the user is no longer
> interested in scrolling to the fragment, then abort these
> steps.
>
> 2. Scroll to the fragment given `document` [and
> `allow text directive scroll`.]
>
> 3. If document's indicated part is still null, then try to scroll
> to the fragment for `document`[ and
> `allow text directive scroll`].
> :::

Amend the [update document for history step
application](https://html.spec.whatwg.org/multipage/browsing-the-web.html#update-document-for-history-step-application) steps to take a boolean
`allow text directive scroll` and use it when scrolling to a
fragment:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> To update document for history step application given a Document
> document, a session history entry entry, a boolean doNotReactivate,
> integers scriptHistoryLength and scriptHistoryIndex, an optional list
> of session history entries entriesForNavigationAPI, [and a boolean
> `allow text directive scroll`]:
>
> 1. Let documentIsNew be true if `document`'s latest entry
> is null; otherwise false.
>
> 2. \...
>
> 3. If documentsEntryChanged is true, then:
> 1. Let oldURL be document's latest entry's URL.
>
> 2. \...
>
> 4. If documentIsNew is true, then:
>
> 1. Try to scroll to the fragment with `document` [and
> `allow text directive scroll`.]
> :::

Amend the [apply the history
step](https://html.spec.whatwg.org/multipage/browsing-the-web.html#apply-the-history-step) algorithm to take a boolean
`allow text directive scroll` and pass it through when
calling [update document for history step
application](https://html.spec.whatwg.org/multipage/browsing-the-web.html#update-document-for-history-step-application) :

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> To apply the history step given a non-negative integer step to a
> traversable navigable traversable, with boolean checkForCancelation,
> source snapshot params-or-null sourceSnapshotParams, navigable-or-null
> initiatorToCheck, user navigation involvement-or-null
> userInvolvementForNavigateEvents, [and boolean
> `allow text directive scroll` (default false)]
> perform the following steps. They return \"initiator-disallowed\",
> \"canceled-by-beforeunload\", \"canceled-by-navigate\", or
> \"applied\".
>
> 14. While completedChangeJobs does not equal totalChangeJobs:
>
> 1. \...
>
> 2. Queue a global task on the navigation and traversal task
> source given navigable's active window to run the steps:
> 1. If changingNavigableContinuation's update-only is false,
> then:
>
> 1. \...
>
> 2. Activate history entry `targetEntry` for
> navigable.
>
> 2. Let updateDocument be an algorithm step which performs
> update document for history step application given
> `targetEntry`'s document,
> `targetEntry`, changingNavigableContinuation's
> update-only, scriptHistoryLength, scriptHistoryIndex,
> entriesForNavigationAPI, [and
> `allow text directive scroll`]
>
> 3. If `targetEntry`'s document is equal to
> displayedDocument, then perform updateDocument.
>
> 15. Let totalNonchangingJobs be the size of
> nonchangingNavigablesThatStillNeedUpdates.
> :::

Amend the [apply the push/replace history
step](https://html.spec.whatwg.org/multipage/browsing-the-web.html#apply-the-push%2Freplace-history-step) to take and pass
`allow text directive scrolling` to apply the history step:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> To apply the push/replace history step given a non-negative integer
> `step` to a traversable navigable `traversable`,
> [with boolean `allow text directive scroll` (default
> false)]:
>
> Return the result of applying the history step `step` to
> `traversable` given false, null, null, null,
> [`allow text directive scroll`].
> :::

 The `allow text directive scroll` is
intentionally not set for traversal and reload cases. This avoids
extensive plumbing and checks for initiator origin and user involvement
and history scroll state should take precedence anyway. The text
directive may still be used as the indicated part of the document so
highlights will be restored.

Amend the [finalize a cross-document
navigation](https://html.spec.whatwg.org/multipage/browsing-the-web.html#finalize-a-cross-document-navigation) to take a `user involvement` parameter and
compute and pass `allow text directive scrolling` to apply
the push/replace history step:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> To finalize a cross-document navigation given a navigable navigable,
> history handling behavior historyHandling, session history entry
> historyEntry, [ and [user navigation
> involvement](https://html.spec.whatwg.org/multipage/browsing-the-web.html#user-navigation-involvement) `user involvement` (default
> \"none\")]:
>
> 1. Assert: this is running on navigable's traversable navigable's
> session history traversal queue.
>
> 2. \...
>
> 3. [Let `allow text directive scroll` be the result of
> [checking if a text directive can be
> scrolled](#check-if-a-text-directive-can-be-scrolled), given `historyEntry`'s
> [document](https://html.spec.whatwg.org/multipage/browsing-the-web.html#she-document), `historyEntry`'s [document
> state](https://html.spec.whatwg.org/multipage/browsing-the-web.html#she-document-state)'s [initiator
> origin](https://html.spec.whatwg.org/multipage/browsing-the-web.html#document-state-initiator-origin), and `user involvement`]
>
> 4. Apply the push/replace history step targetStep to traversable,
> [with `allow text directive scroll`.]
> :::

Amend the
[navigate](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigate) algorithm to pass `user involvement` to the
finalize a cross-document navigation steps:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> 1. \...
>
> 2. . In parallel, run these steps:
> 1. \...
>
> 2. . Attempt to populate the history entry's document for
> historyEntry, given navigable, \"navigate\",
> sourceSnapshotParams, targetSnapshotParams, navigationId,
> navigationParams, cspNavigationType, with allowPOST set to
> true and completionSteps set to the following step:
> 1. Append session history traversal steps to navigable's
> traversable to finalize a cross-document navigation given
> navigable, historyHandling, historyEntry, [and
> `userInvolvement`].
> :::

Amend the [Navigate to a
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigate-fragid) algorithm to take an `initiator origin`
parameter and pass the `allow text directive scroll` flag
when scrolling to the fragment:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> To navigate to a fragment given a navigable navigable, a URL url, a
> history handling behavior historyHandling, a user navigation
> involvement `userInvolvement`, a serialized state-or-null
> navigationAPIState, navigation ID navigationId, [an
> [origin](https://html.spec.whatwg.org/multipage/browsers.html#concept-origin) `initiator origin`]:
>
> 1. Let navigation be `navigable`'s active window's
> navigation API.
>
> 2. \...
>
> 3. Update document for history step application given navigable's
> active document, historyEntry, true, scriptHistoryIndex, and
> scriptHistoryLength.
>
> 4. Update the navigation API entries for a same-document navigation
> given navigation, historyEntry, and historyHandling.
>
> 5. [Let `allow text directive scroll` be the result of
> [checking if a text directive can be
> scrolled](#check-if-a-text-directive-can-be-scrolled), given `navigable`'s [active
> document](https://html.spec.whatwg.org/multipage/document-sequences.html#nav-document), `initiator origin`, and
> `userInvolvement`]
>
> 6. Scroll to the fragment given `navigable`'s active
> document[, and `allow text directive scroll`.]
> :::

Amend the
[navigate](https://html.spec.whatwg.org/multipage/browsing-the-web.html#navigate) algorithm to pass the initiator origin when performing
a fragment navigation:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> 10. If the navigation must be a replace given url and navigable's
> active document, then set historyHandling to \"replace\".
>
> 11. If all of the following are true:
>
> - documentResource is null;
>
> - response is null;
>
> - url equals navigable's active session history entry's URL with
> exclude fragments set to true; and
>
> - url's fragment is non-null,
>
> then:
>
> 1. Navigate to a fragment given navigable, url, historyHandling,
> userInvolvement, navigationAPIState, navigationId, [and
> ` initiatorOriginSnapshot`]
>
> 2. Let navigation be `navigable`'s active window's
> navigation API.
> :::

#### 3.5.5. Restricting Scroll on Load

This section defines how the `force-load-at-top` policy is used to
prevent all types of scrolling when loading a new document, including
but not limited to text directives.

Need to decide how `force-load-at-top`
interacts with the Navigation API. [\[Issue
#WICG/scroll-to-text-fragment#242\]](https://github.com/WICG/scroll-to-text-fragment/issues/242)

Amend the [restore persisted
state](https://html.spec.whatwg.org/multipage/browsing-the-web.html#restore-persisted-state) steps to take a new boolean parameter which suppresses
scroll restoration:

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> To restore persisted state from a session history entry
> `entry` [, and boolean
> `suppressScrolling`]:
>
> 1. If entry's scroll restoration mode is \"auto\",
> [`suppressScrolling` is false,] and entry's
> document's relevant global object's navigation API's suppress
> normal scroll restoration during ongoing navigation is false, then
> restore scroll position data given entry.
>
> 2. \...
> :::

Amend the [update document for history step
application](https://html.spec.whatwg.org/multipage/browsing-the-web.html#update-document-for-history-step-application) steps to check the `force-load-at-top` policy and avoid
scrolling in a new document if it's set.

> **Monkeypatching
> [\[HTML\]](#biblio-html "HTML Standard"):**
>
> ::: monkeypatch
> 1. \...
>
> 2. Set document's history object's length to scriptHistoryLength.
>
> 3. [Let `scrollingBlockedInNewDocument` be the result of
> [getting the policy
> value](https://wicg.github.io/document-policy#algo-get-policy-value)
> for `force-load-at-top` for `document`.]
>
> 4. If documentsEntryChanged is true, then:
>
> 1. Let oldURL be document's latest entry's URL.
>
> 2. \...
>
> 3. If documentIsNew is false, then:
> 1. Update the navigation API entries for a same-document
> navigation given navigation, entry, and \"traverse\".
>
> 2. Fire an event named popstate\...
>
> 3. Restore persisted state given entry [and
> `suppressScrolling` set to false.]
>
> 4. If oldURL's fragment is not equal to\...
>
> 4. Otherwise,
>
> 1. Assert: entriesForNavigationAPI is given.
>
> 2. Restore persisted state given entry [and
> `scrollingBlockedInNewDocument`.]
>
> 3. Initialize the navigation API entries for a new document
> given navigation, entriesForNavigationAPI, and entry.
>
> 5. If documentIsNew is true, then:
>
> 1. [If `scrollingBlockedInNewDocument` is
> false,] try to scroll to the fragment for document.
>
> 2. At this point scripts may run for the newly-created document
> document.
>
> 6. Otherwise, if documentsEntryChanged is false and doNotReactivate
> is false, then:
>
> 1. \...
> :::

### 3.6. Navigating to a Text Fragment

The text fragment specification proposes an amendment to [HTML
§ 7.4.2.3.3 Fragment
navigations](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-fragid).
In summary, if a [text
directive](#text-directive)
is present and a match is found in the page, the text fragment takes
precedent over the element fragment as the indicated part. We amend the
HTML Document's indicated part processing model to return a
[range](https://dom.spec.whatwg.org/#concept-range), rather than an
[element](https://dom.spec.whatwg.org/#concept-element), that will be scrolled into view.

To find the [first common ancestor] of two nodes `nodeA`
and `nodeB`, follow these steps:

1. Let `commonAncestor` be `nodeA`.

2. While `commonAncestor` is non-null and is not a
 [shadow-including inclusive
 ancestor](https://dom.spec.whatwg.org/#concept-shadow-including-inclusive-ancestor) of `nodeB`, let
 `commonAncestor` be `commonAncestor`'s
 [shadow-including
 parent](#shadow-including-parent).

3. Return `commonAncestor`.

To find the [shadow-including parent] of `node` follow
these steps:

1. If `node` is a [shadow
 root](https://dom.spec.whatwg.org/#concept-shadow-root), return `node`'s
 [host](https://dom.spec.whatwg.org/#concept-documentfragment-host).

2. Otherwise, return `node`'s
 [parent](https://dom.spec.whatwg.org/#concept-tree-parent).

#### 3.6.1. Finding Ranges in a Document

This section outlines several algorithms and definitions that specify
how to turn a full fragment directive string into a list of
[Ranges](https://dom.spec.whatwg.org/#concept-range) in the document.

At a high level, we take a fragment directive string that looks like
this:

 text=prefix-,foo&unknown&text=bar,baz

We break this up into the individual text directives:

 text=prefix-,foo
 text=bar,baz

For each text directive, we perform a search in the document for the
first instance of rendered text that matches the restrictions in the
directive. Each search is independent of any others; that is, the result
is the same regardless of how many other directives are provided or
their match result.

If a directive successfully matches to text in the document, it returns
a
[range](https://dom.spec.whatwg.org/#concept-range) indicating that match in the document. The [invoke text
directives](#invoke-text-directives) steps are the high level API provided by this section.
These return a
[list](https://infra.spec.whatwg.org/#list) of
[ranges](https://dom.spec.whatwg.org/#concept-range) that were matched by the individual directive matching
steps, in the order the directives were specified in the fragment
directive string.

If a directive was not matched, it does not add an item to the returned
list.

To [invoke text directives], given as input a
[list](https://infra.spec.whatwg.org/#list) of [text
directives](#text-directive)
`text directives` and a
[Document](https://dom.spec.whatwg.org/#concept-document) `document`, run these steps:

This algorithm returns a
[list](https://infra.spec.whatwg.org/#list) of
[ranges](https://dom.spec.whatwg.org/#concept-range) that are to be visually indicated, the first of which
will be scrolled into view (if the UA scrolls automatically).

1. Let `ranges` be a
 [list](https://infra.spec.whatwg.org/#list) of
 [ranges](https://dom.spec.whatwg.org/#concept-range), initially empty.

2. [For
 each](https://infra.spec.whatwg.org/#list-iterate) [text
 directive](#text-directive) `directive` of
 `text directives`:

 1. If the result of running [find a range from a text
 directive](#find-a-range-from-a-text-directive) given `directive` and
 `document` is non-null, then
 [append](https://infra.spec.whatwg.org/#list-append) it to `ranges`.

3. Return `ranges`.

To [find a range from a text
directive], given a [text
directive](#text-directive)
`parsedValues` and
[Document](https://dom.spec.whatwg.org/#concept-document) `document`, run the following steps:

This algorithm takes as input a successfully parsed text directive and a
document in which to search. It returns a
[range](https://dom.spec.whatwg.org/#concept-range) that points to the first text passage within the
document that matches the searched-for text and satisfies the
surrounding context. Returns null if no such passage exists.

[end](#text-directive-end)
can be null. If omitted, this is an \"exact\" search and the returned
[range](https://dom.spec.whatwg.org/#concept-range) will contain a string exactly matching
[start](#text-directive-start). If
[end](#text-directive-end)
is provided, this is a \"range\" search; the returned
[range](https://dom.spec.whatwg.org/#concept-range) will start with
[start](#text-directive-start) and end with
[end](#text-directive-end). In the normative text below, we'll call a text passage
that matches the provided
[start](#text-directive-start) and
[end](#text-directive-end), regardless of which mode we're in, the \"matching
text\".

Either or both of
[prefix](#text-directive-prefix) and
[suffix](#text-directive-suffix) can be null, in which case context on that side of a
match is not checked. E.g. If
[prefix](#text-directive-prefix) is null, text is matched without any requirement on
what text precedes it.

While the matching text and its prefix/suffix can span across
block-boundaries, the individual parameters to these steps cannot. That
is, each of
[prefix](#text-directive-prefix),
[start](#text-directive-start),
[end](#text-directive-end), and
[suffix](#text-directive-suffix) will only match text within a single block.

:~:text=The quick,lazy dog

will fail to match in

 <div>The<div> </div>quick brown fox</div>
 <div>jumped over the lazy dog</div>

because the starting string \"The quick\" does not appear within a
single, uninterrupted block. The instance of \"The quick\" in the
document has a block element between \"The\" and \"quick\".

It does, however, match in this example:

 <div>The quick brown fox</div>
 <div>jumped over the lazy dog</div>

1. Let `searchRange` be a
 [range](https://dom.spec.whatwg.org/#concept-range) with
 [start](https://dom.spec.whatwg.org/#concept-range-start) (`document`, 0) and
 [end](https://dom.spec.whatwg.org/#concept-range-end) (`document`, `document`'s
 [length](https://dom.spec.whatwg.org/#concept-node-length))

2. While `searchRange` is not
 [collapsed](https://dom.spec.whatwg.org/#range-collapsed):

 1. Let `potentialMatch` be null.

 2. If `parsedValues`'s
 [prefix](#text-directive-prefix) is not null:

 1. Let `prefixMatch` be the the result of running
 the [find a string in
 range](#find-a-string-in-range) steps with `query`
 `parsedValues`'s
 [prefix](#text-directive-prefix), `searchRange`
 `searchRange`, `wordStartBounded` true
 and `wordEndBounded` false.

 2. If `prefixMatch` is null, return null.

 3. Set `searchRange`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start) to the first [boundary
 point](https://dom.spec.whatwg.org/#concept-range-bp)
 [after](https://dom.spec.whatwg.org/#concept-range-bp-after) `prefixMatch`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start)

 4. Let `matchRange` be a
 [range](https://dom.spec.whatwg.org/#concept-range) whose
 [start](https://dom.spec.whatwg.org/#concept-range-start) is `prefixMatch`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end) and
 [end](https://dom.spec.whatwg.org/#concept-range-end) is `searchRange`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end).

 5. Advance `matchRange`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start) to the [next non-whitespace
 position](#next-non-whitespace-position).

 6. If `matchRange` is
 [collapsed](https://dom.spec.whatwg.org/#range-collapsed) return null.

 :::
 This can happen if `prefixMatch`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end) or its subsequent non-whitespace position
 is at the end of the document.
 :::

 7. [Assert](https://infra.spec.whatwg.org/#assert): `matchRange`'s [start
 node](https://dom.spec.whatwg.org/#concept-range-start-node) is a
 [`Text`](https://dom.spec.whatwg.org/#text) node.

 :::
 `matchRange`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start) now points to the next non-whitespace text
 data following a matched prefix.
 :::

 8. Let `mustEndAtWordBoundary` be true if
 `parsedValues`'s
 [end](#text-directive-end) is non-null or `parsedValues`'s
 [suffix](#text-directive-suffix) is null, false otherwise.

 9. Set `potentialMatch` to the result of running the
 [find a string in
 range](#find-a-string-in-range) steps with `query`
 `parsedValues`'s
 [start](#text-directive-start), `searchRange`
 `matchRange`, `wordStartBounded`
 false, and `wordEndBounded`
 `mustEndAtWordBoundary`.

 10. If `potentialMatch` is null, return null.

 11. If `potentialMatch`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start) is not `matchRange`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start), then
 [continue](https://infra.spec.whatwg.org/#iteration-continue).

 :::
 In this case, we found a prefix but it was followed by
 something other than a matching text so we'll continue
 searching for the next instance of
 [prefix](#text-directive-prefix).
 :::

 3. Otherwise:

 1. Let `mustEndAtWordBoundary` be true if
 `parsedValues`'s
 [end](#text-directive-end) is non-null or `parsedValues`'s
 [suffix](#text-directive-suffix) is null, false otherwise.

 2. Set `potentialMatch` to the result of running the
 [find a string in
 range](#find-a-string-in-range) steps with `query`
 `parsedValues`'s
 [start](#text-directive-start), `searchRange`
 `searchRange`, `wordStartBounded`
 true, and `wordEndBounded`
 `mustEndAtWordBoundary`.

 3. If `potentialMatch` is null, return null.

 4. Set `searchRange`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start) to the first [boundary
 point](https://dom.spec.whatwg.org/#concept-range-bp)
 [after](https://dom.spec.whatwg.org/#concept-range-bp-after) `potentialMatch`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start)

 4. Let `rangeEndSearchRange` be a
 [range](https://dom.spec.whatwg.org/#concept-range) whose
 [start](https://dom.spec.whatwg.org/#concept-range-start) is `potentialMatch`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end) and whose
 [end](https://dom.spec.whatwg.org/#concept-range-end) is `searchRange`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end).

 5. While `rangeEndSearchRange` is not
 [collapsed](https://dom.spec.whatwg.org/#range-collapsed):

 1. If `parsedValues`'s
 [end](#text-directive-end) item is non-null, then:

 1. Let `mustEndAtWordBoundary` be true if
 `parsedValues`'s
 [suffix](#text-directive-suffix) is null, false otherwise.

 2. Let `endMatch` be the result of running the
 [find a string in
 range](#find-a-string-in-range) steps with `query`
 `parsedValues`'s
 [end](#text-directive-end), `searchRange`
 `rangeEndSearchRange`,
 `wordStartBounded` true, and
 `wordEndBounded`
 `mustEndAtWordBoundary`.

 3. If `endMatch` is null then return null.

 4. Set `potentialMatch`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end) to `endMatch`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end).

 2. [Assert](https://infra.spec.whatwg.org/#assert): `potentialMatch` is non-null,
 not
 [collapsed](https://dom.spec.whatwg.org/#range-collapsed) and represents a range exactly containing
 an instance of matching text.

 3. If `parsedValues`'s
 [suffix](#text-directive-suffix) is null, return
 `potentialMatch`.

 4. Let `suffixRange` be a
 [range](https://dom.spec.whatwg.org/#concept-range) with
 [start](https://dom.spec.whatwg.org/#concept-range-start) equal to `potentialMatch`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end) and
 [end](https://dom.spec.whatwg.org/#concept-range-end) equal to `searchRange`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end).

 5. Advance `suffixRange`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start) to the [next non-whitespace
 position](#next-non-whitespace-position).

 6. Let `suffixMatch` be result of running the [find
 a string in
 range](#find-a-string-in-range) steps with `query`
 `parsedValues`'s
 [suffix](#text-directive-suffix), `searchRange`
 `suffixRange`, `wordStartBounded`
 false, and `wordEndBounded` true.

 7. If `suffixMatch` is null then return null.

 :::
 If the suffix doesn't appear in the remaining text of the
 document, there's no possible way to make a match.
 :::

 8. If `suffixMatch`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start) is `suffixRange`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start), return `potentialMatch`.

 9. If `parsedValues`'s
 [end](#text-directive-end) item is null then
 [break](https://infra.spec.whatwg.org/#iteration-break);

 :::
 If this is an exact match and the suffix doesn't match,
 start searching for the next range start by breaking out of
 this loop without `rangeEndSearchRange` being
 collapsed. If we're looking for a range match, we'll
 continue iterating this inner loop since the range start
 will already be correct.
 :::

 10. Set `rangeEndSearchRange`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start) to `potentialMatch`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end).

 :::
 Otherwise, it is possible that we found the correct range
 start, but not the correct range end. Continue the inner
 loop to keep searching for another matching instance of
 rangeEnd.
 :::

 6. If `rangeEndSearchRange` is
 [collapsed](https://dom.spec.whatwg.org/#range-collapsed) then:

 1. [Assert](https://infra.spec.whatwg.org/#assert): `parsedValues`'s
 [end](#text-directive-end) item is non-null

 2. Return null

 :::
 This can only happen for range matches due to the
 [break](https://infra.spec.whatwg.org/#iteration-break) for exact matches in step 9 of the above
 loop. If we couldn't find a valid rangeEnd+suffix pair
 anywhere in the doc then there's no possible way to make a
 match.
 :::

3. Return null

- [find-range-from-text-directive.html](https://wpt.fyi/results/scroll-to-text-fragment/find-range-from-text-directive.html "scroll-to-text-fragment/find-range-from-text-directive.html")
 [[(live
 test)]](http://wpt.live/scroll-to-text-fragment/find-range-from-text-directive.html)
 [[(source)]](https://github.com/web-platform-tests/wpt/blob/master/scroll-to-text-fragment/find-range-from-text-directive.html)

To advance a
[range](https://dom.spec.whatwg.org/#concept-range) `range`'s
[start](https://dom.spec.whatwg.org/#concept-range-start) to the [next non-whitespace
position] follow the steps:

1. While `range` is not collapsed:

 1. Let `node` be `range`'s [start
 node](https://dom.spec.whatwg.org/#concept-range-start-node).

 2. Let `offset` be `range`'s [start
 offset](https://dom.spec.whatwg.org/#concept-range-start-offset).

 3. If `node` is part of a [non-searchable
 subtree](#non-searchable-subtree) or if `node` is not a [visible text
 node](#visible-text-node) or if `offset` is equal to
 `node`'s
 [length](https://dom.spec.whatwg.org/#concept-node-length) then:

 1. Set `range`'s [start
 node](https://dom.spec.whatwg.org/#concept-range-start-node) to the next node, in [shadow-including tree
 order](https://dom.spec.whatwg.org/#concept-shadow-including-tree-order).

 2. Set `range`'s [start
 offset](https://dom.spec.whatwg.org/#concept-range-start-offset) to 0.

 3. [Continue](https://infra.spec.whatwg.org/#iteration-continue).

 4. If the [substring
 data](https://dom.spec.whatwg.org/#concept-cd-substring) of `node` at offset
 `offset` and count 6 is equal to the string
 \"\&nbsp;\" then:

 1. Add 6 to `range`'s [start
 offset](https://dom.spec.whatwg.org/#concept-range-start-offset).

 5. Otherwise, if the [substring
 data](https://dom.spec.whatwg.org/#concept-cd-substring) of `node` at offset
 `offset` and count 5 is equal to the string \"&nbsp\"
 then:

 1. Add 5 to `range`'s [start
 offset](https://dom.spec.whatwg.org/#concept-range-start-offset).

 6. Otherwise:

 1. Let `cp` be the [code
 point](https://infra.spec.whatwg.org/#code-point) at the `offset` index in
 `node`'s
 [data](https://dom.spec.whatwg.org/#concept-cd-data).

 2. If `cp` does not have the
 [White_Space](http://www.unicode.org/reports/tr44/#White_Space)
 property set, return.

 3. Add 1 to `range`'s [start
 offset](https://dom.spec.whatwg.org/#concept-range-start-offset).

To [find a string in range] given a
[string](https://infra.spec.whatwg.org/#string) `query`, a
[range](https://dom.spec.whatwg.org/#concept-range) `searchRange`, and booleans
`wordStartBounded` and `wordEndBounded`, run these
steps:

This algorithm will return a
[range](https://dom.spec.whatwg.org/#concept-range) that represents the first instance of the
`query` text that is fully contained within
`searchRange`, optionally restricting itself to matches that
start and/or end at word boundaries (see [§ 3.6.2 Word
Boundaries](#word-boundaries)). Returns null if none is found.

The basic premise of this algorithm is to walk all searchable text nodes
within a block, collecting them into a list. The list is then
concatenated into a single string in which we can search, using the node
list to determine offsets with a node so we can return a
[range](https://dom.spec.whatwg.org/#concept-range).

Collection breaks when we hit a block node, e.g. searching over this
tree:

 <div>
 a<em>b</em>c<div>d</div>e
 </div>

Will perform a search on \"abc\", then on \"d\", then on \"e\".

Thus, `query` will only match text that is continuous (i.e.
uninterrupted by a block-level container) within a single block-level
container.

1. While `searchRange` is not
 [collapsed](https://dom.spec.whatwg.org/#range-collapsed):

 1. Let `curNode` be `searchRange`'s [start
 node](https://dom.spec.whatwg.org/#concept-range-start-node).

 2. If `curNode` is part of a [non-searchable
 subtree](#non-searchable-subtree):

 1. Set `searchRange`'s [start
 node](https://dom.spec.whatwg.org/#concept-range-start-node) to the next node, in [shadow-including tree
 order](https://dom.spec.whatwg.org/#concept-shadow-including-tree-order), that isn't a [shadow-including
 descendant](https://dom.spec.whatwg.org/#concept-shadow-including-descendant) of `curNode`.

 2. Set `searchRange`'s [start
 offset](https://dom.spec.whatwg.org/#concept-range-start-offset) to 0.

 3. [Continue](https://infra.spec.whatwg.org/#iteration-continue).

 3. If `curNode` is not a [visible text
 node](#visible-text-node):

 1. Set `searchRange`'s [start
 node](https://dom.spec.whatwg.org/#concept-range-start-node) to the next node, in [shadow-including tree
 order](https://dom.spec.whatwg.org/#concept-shadow-including-tree-order), that is not a
 [doctype](https://dom.spec.whatwg.org/#concept-doctype).

 2. Set `searchRange`'s [start
 offset](https://dom.spec.whatwg.org/#concept-range-start-offset) to 0.

 3. [Continue](https://infra.spec.whatwg.org/#iteration-continue).

 4. Let `blockAncestor` be the [nearest block
 ancestor](#nearest-block-ancestor) of `curNode`.

 5. Let `textNodeList` be a
 [list](https://infra.spec.whatwg.org/#list) of
 [`Text`](https://dom.spec.whatwg.org/#text) nodes, initially empty.

 6. While `curNode` is a [shadow-including
 descendant](https://dom.spec.whatwg.org/#concept-shadow-including-descendant) of `blockAncestor` and the position
 of the [boundary
 point](https://dom.spec.whatwg.org/#concept-range-bp) (`curNode`, 0) is not
 [after](https://dom.spec.whatwg.org/#concept-range-bp-after) `searchRange`'s
 [end](https://dom.spec.whatwg.org/#concept-range-end):

 1. If `curNode` [has block-level
 display](#has-block-level-display) then
 [break](https://infra.spec.whatwg.org/#iteration-break).

 2. If `curNode` is [search
 invisible](#search-invisible):

 1. Set `curNode` to the next node, in
 [shadow-including tree
 order](https://dom.spec.whatwg.org/#concept-shadow-including-tree-order), that isn't a [shadow-including
 descendant](https://dom.spec.whatwg.org/#concept-shadow-including-descendant) of `curNode`.

 2. [Continue](https://infra.spec.whatwg.org/#iteration-continue).

 3. If `curNode` is a [visible text
 node](#visible-text-node) then append it to
 `textNodeList`.

 4. Set `curNode` to the next node in
 [shadow-including tree
 order](https://dom.spec.whatwg.org/#concept-shadow-including-tree-order).

 7. Run the [find a range from a node
 list](#find-a-range-from-a-node-list) steps given `query`,
 `searchRange`, `textNodeList`,
 `wordStartBounded` and `wordEndBounded` as
 input. If the resulting
 [range](https://dom.spec.whatwg.org/#concept-range) is not null, then return it.

 8. If `curNode` is null, then
 [break](https://infra.spec.whatwg.org/#iteration-break).

 9. [Assert](https://infra.spec.whatwg.org/#assert): `curNode`
 [follows](https://dom.spec.whatwg.org/#concept-tree-following) `searchRange`'s [start
 node](https://dom.spec.whatwg.org/#concept-range-start-node).

 10. Set `searchRange`'s
 [start](https://dom.spec.whatwg.org/#concept-range-start) to the [boundary
 point](https://dom.spec.whatwg.org/#concept-range-bp) (`curNode`, 0).

2. Return null.

A node is [search invisible] if it is an
[element](https://dom.spec.whatwg.org/#concept-element) in the [HTML
namespace](https://infra.spec.whatwg.org/#html-namespace) and meets any of the following conditions:

1. The [computed
 value](https://drafts.csswg.org/css-cascade-5/#computed-value) of its
 [display](https://drafts.csswg.org/css-display-4/#propdef-display) property is
 [none](https://drafts.csswg.org/css-display-4/#valdef-display-none).

2. If the node [serializes as
 void](https://html.spec.whatwg.org/multipage/parsing.html#serializes-as-void).

3. Is any of the following types:
 [`HTMLIFrameElement`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#htmliframeelement),
 [`HTMLImageElement`](https://html.spec.whatwg.org/multipage/embedded-content.html#htmlimageelement),
 [`HTMLMeterElement`](https://html.spec.whatwg.org/multipage/form-elements.html#htmlmeterelement),
 [`HTMLObjectElement`](https://html.spec.whatwg.org/multipage/iframe-embed-object.html#htmlobjectelement),
 [`HTMLProgressElement`](https://html.spec.whatwg.org/multipage/form-elements.html#htmlprogresselement),
 [`HTMLStyleElement`](https://html.spec.whatwg.org/multipage/semantics.html#htmlstyleelement),
 [`HTMLScriptElement`](https://html.spec.whatwg.org/multipage/scripting.html#htmlscriptelement),
 [`HTMLVideoElement`](https://html.spec.whatwg.org/multipage/media.html#htmlvideoelement),
 [`HTMLAudioElement`](https://html.spec.whatwg.org/multipage/media.html#htmlaudioelement)

4. Is a
 [`select`](https://html.spec.whatwg.org/multipage/form-elements.html#the-select-element) element whose
 [`multiple`](https://html.spec.whatwg.org/multipage/form-elements.html#attr-select-multiple) content attribute is absent.

A node is part of a [non-searchable subtree] if it is or has a
[shadow-including
ancestor](https://dom.spec.whatwg.org/#concept-shadow-including-ancestor) that is [search
invisible](#search-invisible).

A node is a [visible text node] if it is a
[`Text`](https://dom.spec.whatwg.org/#text) node, the [computed
value](https://drafts.csswg.org/css-cascade-5/#computed-value) of its [parent
element](https://dom.spec.whatwg.org/#parent-element)\'s
[visibility](https://drafts.csswg.org/css-display-4/#propdef-visibility) property is
[visible](https://drafts.csswg.org/css-display-4/#valdef-visibility-visible), and it is [being
rendered](https://html.spec.whatwg.org/multipage/rendering.html#being-rendered).

A node [has block-level display] if it is an
[element](https://dom.spec.whatwg.org/#concept-element) and the [computed
value](https://drafts.csswg.org/css-cascade-5/#computed-value) of its
[display](https://drafts.csswg.org/css-display-4/#propdef-display) property is any of
[block](https://drafts.csswg.org/css-display-4/#valdef-display-block),
[table](https://drafts.csswg.org/css-display-4/#valdef-display-table),
[flow-root](https://drafts.csswg.org/css-display-4/#valdef-display-flow-root),
[grid](https://drafts.csswg.org/css-display-3/#valdef-display-grid),
[flex](https://drafts.csswg.org/css-display-3/#valdef-display-flex),
[list-item](https://drafts.csswg.org/css-display-4/#valdef-display-list-item).

To find the [nearest block ancestor] of a `node` follow
the steps:

1. Let `curNode` be `node`.

2. While `curNode` is non-null

 1. If `curNode` is not a
 [`Text`](https://dom.spec.whatwg.org/#text) node and it [has block-level
 display](#has-block-level-display) then return `curNode`.

 2. Otherwise, set `curNode` to `curNode`'s
 [parent](https://dom.spec.whatwg.org/#concept-tree-parent).

3. Return `node`'s [node
 document](https://dom.spec.whatwg.org/#concept-node-document)\'s [document
 element](https://dom.spec.whatwg.org/#document-element).

To [find a range from a node list] given a search string
`queryString`, a
[range](https://dom.spec.whatwg.org/#concept-range) `searchRange`, a
[list](https://infra.spec.whatwg.org/#list) of
[`Text`](https://dom.spec.whatwg.org/#text) nodes `nodes`, and booleans
`wordStartBounded` and `wordEndBounded`, follow
these steps:

Optionally, this will only return a match if the matched text begins
and/or ends on a [word boundary](#word-boundary). For example:

The query string "range" will always
match in "mountain range", but

1. When requiring a word boundary at the beginning, it will not match
 in "color orange".

2. When requiring a word boundary at the end, it will not match in
 "forest ranger".

See [§ 3.6.2 Word Boundaries](#word-boundaries) for details and more
examples.

1. Let `searchBuffer` be the
 [concatenation](https://infra.spec.whatwg.org/#string-concatenate) of the
 [data](https://dom.spec.whatwg.org/#concept-cd-data) of each item in `nodes`.

 (#issue-96fe4755)
 [data](https://dom.spec.whatwg.org/#concept-cd-data) is not correct here since that's the text data as
 it exists in the DOM. This algorithm means to run over the text as
 rendered (and then convert back to Ranges in the DOM). [\[Issue
 #WICG/scroll-to-text-fragment#98\]](https://github.com/WICG/scroll-to-text-fragment/issues/98)

2. Let `searchStart` be 0.

3. If the first item in `nodes` is
 `searchRange`'s [start
 node](https://dom.spec.whatwg.org/#concept-range-start-node) then set `searchStart` to
 `searchRange`'s [start
 offset](https://dom.spec.whatwg.org/#concept-range-start-offset).

4. Let `start` and `end` be [boundary
 points](https://dom.spec.whatwg.org/#concept-range-bp), initially null.

5. Let `matchIndex` be null.

6. While `matchIndex` is null

 1. Set `matchIndex` to the index of the first instance
 of `queryString` in `searchBuffer`,
 starting at `searchStart`. The string search must be
 performed using a base character comparison, or the [primary
 level](http://www.unicode.org/reports/tr10/#Multi_Level_Comparison),
 as defined in
 [\[UTS10\]](#biblio-uts10 "Unicode Collation Algorithm").

 :::
 Intuitively, this is a case-insensitive search also ignoring
 accents, umlauts, and other marks.
 :::

 2. If `matchIndex` is null, return null.

 3. Let `endIx` be `matchIndex` +
 `queryString`'s
 [length](https://infra.spec.whatwg.org/#string-length).

 :::
 `endIx` is the index of the last character in the
 match + 1.
 :::

 4. Set `start` to the [boundary
 point](https://dom.spec.whatwg.org/#concept-range-bp) result of [get boundary point at
 index](#get-boundary-point-at-index) `matchIndex` run over
 `nodes` with `isEnd` false.

 5. Set `end` to the [boundary
 point](https://dom.spec.whatwg.org/#concept-range-bp) result of [get boundary point at
 index](#get-boundary-point-at-index) `endIx` run over `nodes`
 with `isEnd` true.

 6. If `wordStartBounded` is true and
 `matchIndex` [is not at a word
 boundary](#is-at-a-word-boundary) in `searchBuffer`, given the
 [language](https://html.spec.whatwg.org/multipage/dom.html#language) from `start`'s
 [node](https://dom.spec.whatwg.org/#boundary-point-node) as the `locale`; or
 `wordEndBounded` is true and
 `matchIndex` + `queryString`'s
 [length](https://infra.spec.whatwg.org/#string-length) [is not at a word
 boundary](#is-at-a-word-boundary) in `searchBuffer`, given the
 [language](https://html.spec.whatwg.org/multipage/dom.html#language) from `end`'s
 [node](https://dom.spec.whatwg.org/#boundary-point-node) as the `locale`:

 1. Set `searchStart` to `matchIndex` + 1.

 2. Set `matchIndex` to null.

7. Let `endInset` be 0.

8. If the last item in `nodes` is `searchRange`'s
 [end
 node](https://dom.spec.whatwg.org/#concept-range-end-node) then set `endInset` to
 (`searchRange`'s [end
 node](https://dom.spec.whatwg.org/#concept-range-end-node)\'s
 [length](https://dom.spec.whatwg.org/#concept-node-length) − `searchRange`'s [end
 offset](https://dom.spec.whatwg.org/#concept-range-end-offset))

 :::
 `endInset` is the offset from the last position in the
 last node in the reverse direction. Alternatively, it is the length
 of the node that's not included in the range.
 :::

9. If `matchIndex` + `queryString`'s
 [length](https://infra.spec.whatwg.org/#string-length) is greater than `searchBuffer`'s length
 − `endInset` return null.

 :::
 If the match runs past the end of the search range, return null.
 :::

10. [Assert](https://infra.spec.whatwg.org/#assert): `start` and `end` are
 non-null, valid [boundary
 points](https://dom.spec.whatwg.org/#concept-range-bp) in `searchRange`.

11. Return a
 [range](https://dom.spec.whatwg.org/#concept-range) with
 [start](https://dom.spec.whatwg.org/#concept-range-start) `start` and
 [end](https://dom.spec.whatwg.org/#concept-range-end) `end`.

To [get boundary point at index], given an integer
`index`,
[list](https://infra.spec.whatwg.org/#list) of
[`Text`](https://dom.spec.whatwg.org/#text) nodes `nodes`, and a boolean
`isEnd`, follow these steps:

This is a small helper routine used by the steps above to determine
which node a given index in the concatenated string belongs to.

`isEnd` is used to differentiate start and end indices. An
end index points to the \"one-past-last\" character of the matching
string. If the match ends at node boundary, we want the end offset to
remain within that node, rather than the start of the next node.

1. Let `counted` be 0.

2. For each `curNode` of `nodes`:

 1. Let `nodeEnd` be `counted` +
 `curNode`'s
 [length](https://dom.spec.whatwg.org/#concept-node-length).

 2. If `isEnd` is true, add 1 to `nodeEnd`.

 3. If `nodeEnd` is greater than `index` then:

 1. Return the [boundary
 point](https://dom.spec.whatwg.org/#concept-range-bp) (`curNode`, `index` −
 `counted`).

 4. Increment `counted` by `curNode`'s
 [length](https://dom.spec.whatwg.org/#concept-node-length).

3. Return null.

#### 3.6.2. Word Boundaries

Limiting matching to word boundaries is one of the mitigations to limit
cross-origin information leakage.

See [Intl.Segmenter](https://github.com/tc39/proposal-intl-segmenter), a
proposal to specify unicode segmentation, including word segmentation.
Once specified, this algorithm can be improved by making use of the
Intl.Segmenter API for word boundary matching.

A [word boundary] is defined in
[\[UAX29\]](#biblio-uax29 "Unicode Text Segmentation")
in [Unicode Text Segmentation
§ Word_Boundaries](https://www.unicode.org/reports/tr29/tr29-43.html#Word_Boundaries).
[Unicode Text Segmentation
§ Default_Word_Boundaries](https://www.unicode.org/reports/tr29/tr29-43.html#Default_Word_Boundaries)
defines a default set of what constitutes a word boundary, but as the
specification mentions, a more sophisticated algorithm should be used
based on the locale.

Dictionary-based word bounding should take specific care in locales
without a word-separating character. E.g. In English, words are
separated by the space character (\' \'); however, in Japanese there is
no character that separates one word from the next. In such cases, and
where the alphabet contains fewer than 100 characters, the dictionary
must not contain more than 20% of the alphabet as valid, one-letter
words.

A [locale] is a
[string](https://infra.spec.whatwg.org/#string) containing a valid
[\[BCP47\]](#biblio-bcp47 "Tags for Identifying Languages")
language tag, or the empty string. An empty string indicates that the
primary language is unknown.

A substring is [word bounded] in a
[string](https://infra.spec.whatwg.org/#string) `text`, given
[locales](#locale)
`startLocale` and `endLocale`, if both the
position of its first character [is at a word
boundary](#is-at-a-word-boundary) given `startLocale`, and the position after
its last character [is at a word
boundary](#is-at-a-word-boundary) given `endLocale`.

A number `position` [is at a word
boundary] in a
[string](https://infra.spec.whatwg.org/#string) `text`, given a
[locale](#locale) `locale`,
if, using `locale`, either a [word
boundary](#word-boundary)
immediately precedes the `position`th code unit, or
`text`'s length is more than 0 and `position`
equals either 0 or `text`'s length.

Intuitively, a substring is [word
bounded](#word-bounded) if it
neither begins nor ends in the middle of a word.

In languages with a word separator (e.g. \" \" space) this is (mostly)
straightforward; though there are details covered by the above technical
reports such as new lines, hyphenations, quotes, etc.

Some languages do not have such a separator (notably,
Chinese/Japanese/Korean). Languages such as these requires dictionaries
to determine what a valid word in the given locale is.

Text fragments are restricted such that match terms, when combined with
their adjacent context terms, are word bounded. For example, in an exact
search like `prefix,start,suffix`, `"prefix+start+suffix"` will match
only if the entire result is word bounded. However, in a range search
like `prefix,start,end,suffix`, a match is found only if both
`"prefix+start"` and `"end+suffix"` are word bounded.

The goal is that a third-party must already know the full tokens they
are matching against. A range match like `start,end` must be word
bounded on the inside of the two terms; otherwise a third party could
use this repeatedly to try and reveal a token (e.g. on a page with
`"Balance: 123,456 $"`, a third-party could set
`prefix="Balance: ", end="$"` and vary `start` to try and guess the
numeric token one digit at a time).

For more details, refer to the [Security Review
Doc](https://docs.google.com/document/d/1YHcl1-vE_ZnZ0kL2almeikAj2gkwCq8_5xwIae7PVik/edit#heading=h.78iny7nejmx2)

The substring \"mountain range\" is
word bounded within the string \"An impressive mountain range\" but not
within \"An impressive mountain ranger\".

In the Japanese string
\"[ウィキペディアへようこそ]{lang="ja"}\" (Welcome to Wikipedia),
\"[ようこそ]{lang="ja"}\" (Welcome) is considered word-bounded but
\"[ようこ]{lang="ja"}\" is not.

### 3.7. Indicating The Text Match

The UA may choose to scroll the text fragment into view as part of the
[try to scroll to the
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#try-to-scroll-to-the-fragment) steps or by some other mechanism; however, it is not
required to scroll the match into view.

The UA should visually indicate the matched text in some way such that
the user is made aware of the text match, such as with a high-contrast
highlight.

The UA should provide to the user some method of dismissing the match,
such that the matched text no longer appears visually indicated.

The exact appearance and mechanics of the indication are left as
UA-defined. However, the UA must not use any methods observable by
author script, such as the Document's
[selection](https://w3c.github.io/selection-api/#dfn-selection), to
indicate the text match. Doing so could allow attack vectors for content
exfiltration.

The UA must not visually indicate any provided context terms.

Since the indicator is not part of the document's content, UAs should
consider ways to differentiate it from the page's content as perceived
by the user.

The UA could provide an in-product
help prompt the first few times the indicator appears to help train the
user that it comes from the linking page and is provided by the UA.

#### 3.7.1. URLs in UA features

UAs provide a number of consumers for a document's URL (outside of
programmatic APIs like `window.location`). Examples include a location
bar indicating the URL of the currently visible document, or the URL
used when a user requests to create a bookmark for the current page.

To avoid user confusion, UAs should be consistent in whether such URLs
include the [fragment
directive](#fragment-directive). This section provides a default set of recommendations
for how UAs can handle these cases.

We provide these as a baseline for consistent behavior; however, as
these features don't affect cross-UA interoperability, they are not
strict conformance requirements.

Exact behavior is left up to the implementing UA which can have
differing constraints or reasons for modifying the behavior. e.g. UAs
can allow users to configure defaults or expose UI options so users can
choose whether they prefer to include fragment directives in these URLs.

It's also useful to allow UAs to experiment with providing a better
experience. E.g. perhaps the UA's displayed URL can elide the text
fragment if the user scrolls it out of view?

The general principle is that a URL should include the [fragment
directive](#fragment-directive) only while the visual indicator is visible (i.e. not
dismissed). If the user dismisses the indicator, the URL should reflect
that by also removing the the [fragment
directive](#fragment-directive).

If the URL includes a text fragment but a match wasn't found in the
current page, the UA may choose to omit it from the exposed URL.

A text fragment that isn't found on the page can be useful information
to surface to a user to indicate that the page has changed since the
link was created.

However, it's unlikely to be useful to the user in a bookmark.

A few common examples are provided below.

We use \"text fragment\" and \"fragment directive\" interchangeably here
as text fragments are assumed to be the only kind of directive. If
additional directives are added in the future, the UX in these cases
will have to be re-evaluated separately for new directive types.

##### 3.7.1.1. Location Bar

The location bar's URL should include a text fragment while it is
visually indicated. The [fragment
directive](#fragment-directive) should be stripped from the location bar URL when the
user dismisses the indication.

It is recommended that the text fragment be displayed in the location
bar's URL even if a match wasn't located in the document.

##### 3.7.1.2. Bookmarks

Many UAs provide a \"bookmark\" feature allowing users to store a
convenient link to the current page in the UA's interface.

A newly created bookmark should, by default, include the [fragment
directive](#fragment-directive) in the URL if, and only if, a match was found and the
visual indicator hasn't been dismissed.

Navigating to a URL from a bookmark should process a [fragment
directive](#fragment-directive) as if it were navigated to in a typical navigation.

##### 3.7.1.3. Sharing

Some UAs provide a method for users to share the current page with
others, typically by providing the URL to another app or messaging
service.

When providing a URL in these situations, it should include the
[fragment directive](#fragment-directive) if, and only if, a match was found and the visual
indicator hasn't been dismissed.

### 3.8. Document Policy Integration

This specification defines a [configuration
point](https://wicg.github.io/document-policy#configuration-point) in
[Document
Policy](#biblio-document-policy "Document Policy")
with name \"force-load-at-top\". Its
[type](https://wicg.github.io/document-policy#configuration-point-type)
is `boolean` with [default
value](https://wicg.github.io/document-policy#configuration-point-default-value)
`false`.

When enabled, this policy disables all automatic scroll-on-load
features: text-fragments, element fragments, history scroll restoration.

Suppose the user navigates to
`https://example.com#:~:text=foo`. The example.com server response
includes the header:

 Document-Policy: force-load-at-top

When the page loads, the element containing \"foo\" will be marked as
the indicated part and set as the document's target element. However,
\"foo\" will not be scrolled into view.

Fragment-based scroll blocking from this policy is specified in an
amendment to the [scroll to the
fragment](https://html.spec.whatwg.org/multipage/browsing-the-web.html#scroll-to-the-fragment-identifier) algorithm in the [§ 3.6 Navigating to a Text
Fragment](#navigating-to-text-fragment) section of this document.

History scroll restoration is blocked by amending the [restore persisted
state](https://html.spec.whatwg.org/multipage/browsing-the-web.html#restore-persisted-state) steps by inserting a new step after 2:

3. [Get the document policy
 value](https://wicg.github.io/document-policy#algo-get-policy-value)
 of the \"force-load-at-top\" feature for the
 [Document](https://dom.spec.whatwg.org/#concept-document). If the result is true, then the user agent should
 not restore the scroll position for the
 [Document](https://dom.spec.whatwg.org/#concept-document) or any of its scrollable regions.

### 3.9. Feature Detectability

For feature detectability, we propose adding a new FragmentDirective
interface that is exposed via `document.fragmentDirective` if the UA
supports the feature.

```
[Exposed=Window]
interface FragmentDirective ;
```

We amend the
[`Document`](https://dom.spec.whatwg.org/#document) interface to include a `fragmentDirective` property:

```
partial interface Document {
 [SameObject] readonly attribute FragmentDirective fragmentDirective;
};
```

This object may be used to expose additional information about the text
fragment or other fragment directives in the future.

## 4. Generating Text Fragment Directives

This section is non-normative.

This section contains recommendations for UAs automatically generating
URLs with a [text directive](#text-directive). These recommendations aren't normative but are
provided to ensure generated URLs result in maximally stable and usable
URLs.

### 4.1. Prefer Exact Matching To Range-based

The match text can be provided either as an exact string
\"text=foo%20bar%20baz\" or as a range \"text=foo,bar\".

Prefer to specify the entire string where practical. This ensures that
if the destination page is removed or changed, the intended destination
can still be derived from the URL itself.

Suppose we wish to craft a URL to
https://en.wikipedia.org/wiki/History_of_computing quoting the sentence:

 The first recorded idea of using digital electronics for computing was the
 1931 paper "The Use of Thyratrons for High Speed Automatic Counting of
 Physical Phenomena" by C. E. Wynn-Williams.

We could create a range-based match like so:

<https://en.wikipedia.org/wiki/History_of_computing#:~:text=The%20first%20recorded,Williams>

Or we could encode the entire sentence using an exact match term:

<https://en.wikipedia.org/wiki/History_of_computing#:~:text=The%20first%20recorded%20idea%20of%20using%20digital%20electronics%20for%20computing%20was%20the%201931%20paper%20%22The%20Use%20of%20Thyratrons%20for%20High%20Speed%20Automatic%20Counting%20of%20Physical%20Phenomena%22%20by%20C.%20E.%20Wynn-Williams>

The range-based match is less stable, meaning that if the page is
changed to include another instance of \"The first recorded\" somewhere
earlier in the page, the link will now target an unintended text
snippet.

The range-based match is also less useful semantically. If the page is
changed to remove the sentence, the user won't know what the intended
target was. In the exact match case, the user can read, or the UA can
surface, the text that was being searched for but not found.

Range-based matches can be helpful when the quoted text is excessively
long and encoding the entire string would produce an unwieldy URL.

Text snippets shorter than 300 characters are encouraged to be encoded
using an exact match. Above this limit, the UA can encode the string as
a range-based match.

TODO: Can we determine the above limit in some less arbitrary way?

### 4.2. Use Context Only When Necessary

Context terms allow the [text
directive](#text-directive)
to disambiguate text snippets on a page. However, their use can make the
URL more brittle in some cases. Often, the desired string will start or
end at an element boundary. The context will therefore exist in an
adjacent element. Changes to the page structure could invalidate the
[text directive](#text-directive) since the context and match text will no longer appear
to be adjacent.

Suppose we wish to craft a URL for the
following text:

 <div class="section">HEADER</div>
 <div class="content">Text to quote</div>

We could craft the [text
directive](#text-directive)
as follows:

 text=HEADER-,Text%20to%20quote

However, suppose the page changes to add a \"\[edit\]\" link beside all
section headers. This would now break the URL.

Where a text snippet is long enough and unique, a UAs are encouraged to
avoid adding superfluous context terms.

Use context only if one of the following is true:

- The UA determines the quoted text is ambiguous
- The quoted text contains 3 or fewer words

TODO: Determine the numeric limit above in less arbitrary way.

### 4.3. Determine If Fragment Id Is Needed

When the UA navigates to a URL containing a [text
directive](#text-directive),
it will fallback to scrolling into view a regular element-id based
fragment if it exists and the text fragment isn't found.

This can be useful to provide a fallback, in case the text in the
document changes, invalidating the [text
directive](#text-directive).

Suppose we wish to craft a URL to
https://en.wikipedia.org/wiki/History_of_computing quoting the sentence:

 The earliest known tool for use in computation is the Sumerian abacus

By specifying the section that the text appears in, we ensure that, if
the text is changed or removed, the user will still be pointed to the
relevant section:

<https://en.wikipedia.org/wiki/History_of_computing#Early_computation:~:text=The%20earliest%20known%20tool%20for%20use%20in%20computation%20is%20the%20Sumerian%20abacus>

However, UAs should take care that the fallback element-id fragment is
the correct one:

Suppose the user navigates to
https://en.wikipedia.org/wiki/History_of_computing#Early_computation.
They now scroll down to the Symbolic Computations section. There, they
select a text snippet and choose to create a URL to it:

 By the late 1960s, computer systems could perform symbolic algebraic
 manipulations

Even though the current URL of the page is:
https://en.wikipedia.org/wiki/History_of_computing#Early_computation,
using #Early_computation as a fallback is inappropriate. If the above
sentence is changed or removed, the page will load in the
#Early_computation section which could be quite confusing to the user.

If the UA cannot reliably determine an appropriate fragment to fallback
to, it should remove the fragment id from the URL:

<https://en.wikipedia.org/wiki/History_of_computing#:~:text=By%20the%20late%201960s,%20computer%20systems%20could%20perform%20symbolic%20algebraic%20manipulations>
