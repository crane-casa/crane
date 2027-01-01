::::: non-normative
## 1. Introduction

*This section is non-normative*.

The Custom Highlight API extends the concept of [highlight
pseudo-elements](https://drafts.csswg.org/css-pseudo-4/#highlight-pseudo-element) (see [CSS Pseudo-Elements 4 § 3 Highlight
Pseudo-elements](https://drafts.csswg.org/css-pseudo-4/#highlight-pseudos))
by providing a way for web developers to style the text of arbitrary
Range objects, rather than being limited to the user agent defined
[::selection](https://drafts.csswg.org/css-pseudo-4/#selectordef-selection), [::inactive-selection],
[::spelling-error](https://drafts.csswg.org/css-pseudo-4/#selectordef-spelling-error), and
[::grammar-error](https://drafts.csswg.org/css-pseudo-4/#selectordef-grammar-error). This is useful in a variety of scenarios,
including editing frameworks that wish to implement their own selection,
find-on-page over virtualized documents, multiple selection to represent
online collaboration, or spellchecking frameworks.

The Custom Highlight API provides a programmatic way of adding and
removing highlights that do not affect the underlying DOM structure, but
instead applies styles to text based on
[range](https://dom.spec.whatwg.org/#concept-range) objects, accessed via the [::highlight()]
[pseudo-element](https://drafts.csswg.org/selectors-4/#pseudo-element).

The following code uses the
[::highlight()] pseudo-element to apply a yellow background and
blue foreground color to the text "One two". It does so by adding a
[`Highlight`](#highlight) to
the
[`HighlightRegistry`](#highlightregistry) (both of these are new concepts introduced by this
specification). The [`Highlight`](#highlight) will contain a
[`Range`](https://dom.spec.whatwg.org/#range) whose boundary points surround the text "One two".

```
<style>
 :root::highlight(example-highlight) {
 background-color: yellow;
 color: blue;
 }
</style>
<body><span>One </span><span>two </span><span>three…</span>
<script>
 let r = new Range();
 r.setStart(document.body, 0);
 r.setEnd(document.body, 2);

 CSS.highlights.set("example-highlight", new Highlight(r));
</script>
```

The result would look like:

::: sample-out
[One two ]{style="background-color:yellow;color:blue;"}three...

## 2. Module Interactions

This module depends on the Infra Standard
[\[INFRA\]](#biblio-infra "Infra Standard") and on
WebIDL
[\[WebIDL\]](#biblio-webidl "Web IDL Standard").

It assumes general familiarity with CSS and with the DOM Standard
[\[DOM\]](#biblio-dom "DOM Standard"), and
specifically extends the mechanisms defined in CSS Pseudo-Elements
Module Level 4
[\[css-pseudo-4\]](#biblio-css-pseudo-4 "CSS Pseudo-Elements Module Level 4")
to handle [highlight
pseudo-elements](https://drafts.csswg.org/css-pseudo-4/#highlight-pseudo-element). The Selectors Level 4
[\[selectors-4\]](#biblio-selectors-4 "Selectors Level 4")
specification defines how
[pseudo-elements](https://drafts.csswg.org/selectors-4/#pseudo-element) work in general.

See [References](#references) for a full list of dependencies.

 This draft is an early version. As it matures, the
CSS-WG could decide to keep it as an independent module, or might prefer
to fold it into
[\[css-pseudo-4\]](#biblio-css-pseudo-4 "CSS Pseudo-Elements Module Level 4"),
or a later version of that module.

## 3. Setting up Custom Highlights

### 3.1. Creating Custom Highlights

A [custom highlight] is a collection of
[ranges](https://dom.spec.whatwg.org/#concept-range) representing portions of a document. They do not
necessarily fit into the element tree, and can arbitrarily cross element
boundaries without honoring its nesting structure. They can be used to
affect the appearance of these portions of the document (see [§ 4
Styling Custom Highlights](#styling-highlights)), or to handle to events
associated with them (see [§ 7 Event Handling](#events)).

[Custom highlights](#custom-highlight) are represented by [`Highlight`] objects,
[setlike](https://webidl.spec.whatwg.org/#dfn-setlike) objects whose [set
entries](https://webidl.spec.whatwg.org/#dfn-set-entries) are
[`AbstractRange`](https://dom.spec.whatwg.org/#abstractrange) objects.
[Ranges](https://dom.spec.whatwg.org/#concept-range) can be added to a [custom
highlight] either by passing them to its
constructor, or by using the usual API of
[setlike] objects to manipulate its [set
entries].

 As the
[ranges](https://dom.spec.whatwg.org/#concept-range) in a [custom
highlight](#custom-highlight) are
[`AbstractRange`](https://dom.spec.whatwg.org/#abstractrange) objects, authors can chose between using
[`Range`](https://dom.spec.whatwg.org/#range) objects and
[`StaticRange`](https://dom.spec.whatwg.org/#staticrange) objects. See [§ 5.2 Range Updating and
Invalidation](#range-invalidation) for more details about this choice
and its implications.

 When creating
[`Range`](https://dom.spec.whatwg.org/#range) objects for use in [custom
highlights](#custom-highlight), it is suggested that authors avoid placing
[range](https://dom.spec.whatwg.org/#concept-range) endpoints in the middle of a
[grapheme](https://w3c.github.io/i18n-glossary/#dfn-grapheme), such as when a visible unit of text is comprised of
multiple [Unicode code
points](https://w3c.github.io/i18n-glossary/#dfn-unicode-code-point). Doing so can create undesirable highlighting effects,
such as highlighting only part of an Indic syllable. In addition, care
needs to be taken to avoid placing an endpoint in the middle of a
[supplementary
character](https://w3c.github.io/i18n-glossary/#dfn-supplementary-code-point).

```
enum HighlightType {
 "highlight",
 "spelling-error",
 "grammar-error"
};

[Exposed=Window]
interface Highlight {
 constructor(AbstractRange... initialRanges);
 setlike<AbstractRange>;
 attribute long priority;
 attribute HighlightType type;
};
```

See [§ 4.2.5 Priority of Overlapping Highlights](#priorities) for more
information on the
[`priority`](#dom-highlight-priority) attribute.

See [§ 4.2.6 Highlight types](#highlight-types) for more information on
the [`type`](#dom-highlight-type) attribute.

When the
[`Highlight(AbstractRange... initialRanges)`]
constructor is invoked, run the following steps:

1. Let `highlight` be the new
 [`Highlight`](#highlight)
 object.
2. Set `highlight`'s
 [`priority`](#dom-highlight-priority) to `0`.
3. Set `highlight`'s
 [`type`](#dom-highlight-type) to
 [`highlight`](#dom-highlighttype-highlight).
4. For each `range` of
 [`initialRanges`](#dom-highlight-highlight-initialranges-initialranges), let `rangeArg` be the result of
 [converting](https://webidl.spec.whatwg.org/#dfn-convert-idl-to-javascript-value) `range` to an ECMAScript value, then run
 [the steps for a built-in setlike add
 function](https://webidl.spec.whatwg.org/#js-set-add), with
 `highlight` as the `this` value, and
 `rangeArg` as the argument.
5. Return `highlight`.

### 3.2. Registering Custom Highlights

In order to have any effect, [custom
highlights](#custom-highlight) need to be
[registered](#registered) into the
[highlight registry](#highlight-registry).

The [highlight registry] is accessed via the
[`highlights`](#dom-css-highlights) attribute of the
[`CSS`](https://drafts.csswg.org/cssom-1/#namespacedef-css) namespace, and represents all the [custom
highlights](#custom-highlight) [registered](#registered) for the [current global
object](https://html.spec.whatwg.org/multipage/webappapis.html#current-global-object)'s [associated
Document](https://html.spec.whatwg.org/multipage/nav-history-apis.html#concept-document-window). It is a
[maplike](https://webidl.spec.whatwg.org/#dfn-maplike), and can be updated using the usual methods. It's [map
entries](https://webidl.spec.whatwg.org/#dfn-map-entries) is initially empty.

A [custom highlight](#custom-highlight) is said to be [registered] if it is in the [highlight
registry](#highlight-registry). It stops being
[registered](#registered) if it is
later removed.

```
[Exposed=Window]
partial namespace CSS {
 readonly attribute HighlightRegistry highlights;
};

[Exposed=Window]
interface HighlightRegistry {
 maplike<DOMString, Highlight>;
};
```

To [register](#registered) a
[custom highlight](#custom-highlight), invoke the `set` method of the [highlight
registry](#highlight-registry) which will run [the steps for a built-in maplike set
function](https://webidl.spec.whatwg.org/#js-map-set), with the
[highlight registry] as the `this` value,
the passed-in [custom highlight
name](#custom-highlight-name) as `keyArg`, and the passed-in highlight as
`valueArg`.

The [custom highlight name] assigned to a [custom
highlight](#custom-highlight) when it is
[registered](#registered) is used
to identify the highlight during styling (see [§ 4 Styling Custom
Highlights](#styling-highlights)).

 When registering a [custom
highlight](#custom-highlight), authors are advised to use a [custom highlight
name](#custom-highlight-name) that is a valid CSS
[identifier](https://drafts.csswg.org/css-values-4/#css-css-identifier). Using a name that is not a valid identifier can make
the highlight hard, and in some cases impossible, to style via CSS.

 It is possible to
[register](#registered) a [custom
highlight](#custom-highlight) with more than one [custom highlight
name](#custom-highlight-name). However, using more than one name to style a highlight
will assign the highlight multiple different sets of styles, without a
way to control the stacking order of conflicting styles within these
sets during [painting](#painting). This could be limiting for authors
and could cause confusing painting behavior (see the
[example](#styling-problems-with-multiple-names-per-highlight) below for
more context). Therefore, **authors are advised to only use one name per
highlight during styling**.

```
<style>
 div::highlight(bar) {
 color: red;
 }
 div::highlight(foo) {
 color: green;
 }
</style>
<body><div>abc</div>
<script>
 let div = document.body.firstChild;
 let r = new Range();
 r.setStart(div, 0);
 r.setEnd(div, 1);
 let h = new Highlight(r);
 CSS.highlights.set('foo', h);
 CSS.highlights.set('bar', h);
</script>
```

In the example above, the same [custom
highlight](#custom-highlight) object is
[registered](#registered) under
the names `foo` and `bar`. Since each of the [style
rules](https://drafts.csswg.org/css-syntax-3/#style-rule) target the same highlight and have the same
[specificity](https://drafts.csswg.org/selectors-4/#specificity), authors might expect the last rule to win in cascading
order and the highlighted content to be green. However, each highlight
name gets an independent set of highlight styles, and the highlight will
be painted once per name. In this case, because `foo` was registered
before `bar`, the highlight will be first painted with `foo`'s color
(green) and then with `bar`'s color (red). As a result, the highlighted
content will appear red.

## 4. Styling Custom Highlights

### [4.1. ][ The Custom Highlight Pseudo-element: [::highlight()]]
The [::highlight()]
[pseudo-element](https://drafts.csswg.org/selectors-4/#pseudo-element) (also known as the [custom highlight
pseudo-element]) represents the portion of a document that
is being
[contained](https://dom.spec.whatwg.org/#contained) or [partially
contained](https://dom.spec.whatwg.org/#partially-contained) in all the
[ranges](https://dom.spec.whatwg.org/#concept-range) of the [registered](#registered) [custom
highlight](#custom-highlight) selected by its argument.

### 4.2. Processing Model

#### 4.2.1. Applicable Properties

[Custom highlight
pseudo-elements](#custom-highlight-pseudo-element), like the built-in [highlight
pseudo-elements](https://drafts.csswg.org/css-pseudo-4/#highlight-pseudo-element), can only be styled with a limited set of properties.
See [CSS Pseudo-Elements 4 § 3.2 Styling
Highlights](https://drafts.csswg.org/css-pseudo-4/#highlight-styling)
for the full list.

#### 4.2.2. Default Styles

UAs must not define any default UA stylesheet rules or [paired default
highlight
colors](https://drafts.csswg.org/css-pseudo-4/#paired-default-highlight-colors) for any [custom highlight
pseudo-elements](#custom-highlight-pseudo-element). In other words, when some content is highlighted by an
unstyled custom highlight, its presentation must not change.

#### 4.2.3. Cascading and Inheritance

The
[cascading](https://drafts.csswg.org/css-cascade-6/#cascade) and
[inheritance](https://drafts.csswg.org/css-cascade-5/#css-inheritance) of [custom highlight
pseudo-elements](#custom-highlight-pseudo-element) is handled identically to that of the built-in
[highlight
pseudo-elements](https://drafts.csswg.org/css-pseudo-4/#highlight-pseudo-element), as defined in [CSS Pseudo-Elements 4 § 3.5 Cascading
and Per-Element Highlight
Styles](https://drafts.csswg.org/css-pseudo-4/#highlight-cascade).

#### 4.2.4. Painting

The painting of [custom
highlights](#custom-highlight) is also handled identically to that of the built-in
[highlight
pseudo-elements](https://drafts.csswg.org/css-pseudo-4/#highlight-pseudo-element), as specified in [CSS Pseudo-Elements 4 § 3.4 Area of a
Highlight](https://drafts.csswg.org/css-pseudo-4/#highlight-bounds) and
[CSS Pseudo-Elements 4 § 3.6 Painting the
Highlight](https://drafts.csswg.org/css-pseudo-4/#highlight-painting),
with the following clarifications:

- [Collapsed](https://dom.spec.whatwg.org/#range-collapsed)
 [ranges](https://dom.spec.whatwg.org/#concept-range) are not rendered.
- Overlapping
 [ranges](https://dom.spec.whatwg.org/#concept-range) within a single [custom
 highlight](#custom-highlight) are rendered as if a single range representing the
 union of the overlapping ones had been specified.

 :::::
 (#overlap-ranges-ex) The following example renders in a
 single highlight with semi-transparent blue background, not two
 overlapping ones which can be seen through each other.
 ```
 <style>
 ::highlight(sample) { background-color: rgba(0, 0, 255, 0.3); }
 </style>
 <body>Lorem Ipsum.
 <script>
 let textNode = document.body.firstChild;

 let r1 = new Range();
 r1.setStart(textNode, 1);
 r1.setEnd(textNode, 5);

 let r2 = new Range();
 r2.setStart(textNode, 3);
 r2.setEnd(textNode, 7);

 CSS.highlights.set("sample", new Highlight(r1, r2));
 </script>
 ```

 In other words, this rendering would be correct:

 ::: sample-out
 L[orem I]{style="background-color: rgba(0, 0, 255, 0.3)"}psum.
 :::

 However, this one would be incorrect:

 ::: sample-out
 L[or[em]{style="background-color: rgba(0, 0, 255, 0.3)"}
 I]{style="background-color: rgba(0, 0, 255, 0.3)"}psum.
 :::
 :::::
- The [highlight
 overlays](https://drafts.csswg.org/css-pseudo-4/#highlight-overlay) of the [custom
 highlights](#custom-highlight) are below those of the built-in [highlight
 pseudo-elements](https://drafts.csswg.org/css-pseudo-4/#highlight-pseudo-element) in the stacking order described in [CSS
 Pseudo-Elements 4 § 3.6 Painting the
 Highlight](https://drafts.csswg.org/css-pseudo-4/#highlight-painting).
- The relative stacking order of the [highlight
 overlays](https://drafts.csswg.org/css-pseudo-4/#highlight-overlay) of multiple [custom
 highlights](#custom-highlight) is defined by their
 [priority](#priority) (see [§ 4.2.5
 Priority of Overlapping Highlights](#priorities)).

#### 4.2.5. Priority of Overlapping Highlights

A [custom highlight](#custom-highlight)'s
[`priority`](#dom-highlight-priority) attribute defines its [priority]. This is used to determine the
stacking order of the corresponding [highlight
overlay](https://drafts.csswg.org/css-pseudo-4/#highlight-overlay) during painting operations (see [§ 4.2.4
Painting](#painting)). A higher [priority](#priority) results in being above in the stacking order. A custom
highlight will have a default numerical priority of 0 if its
[`priority`](#dom-highlight-priority) attribute has not been explicitly set.

When two or more [custom
highlights](#custom-highlight) have the same numerical priority, the one most recently
[registered](#registered) has the
higher effective [priority](#priority).

```
<style>
 :root::highlight(foo) {
 color:blue;
 background-color:yellow;
 }
 :root::highlight(bar) {
 background-color:orange;
 }
</style>
<body>Some text
<script>
 let textNode = document.body.firstChild;

 let r1 = new Range();
 r1.setStart(textNode, 0);
 r1.setEnd(textNode, 6);

 let r2 = new Range();
 r2.setStart(textNode, 3);
 r2.setEnd(textNode, 9);

 let h1 = new Highlight(r1);
 let h2 = new Highlight(r2);

 CSS.highlights.set("foo", h1);
 CSS.highlights.set("bar", h2);
</script>
```

As there are no priorities set (i.e. there is a tie between `h1` and
`h2`), the custom highlights\' styles are stacked in order of insertion
into the [highlight
registry](#highlight-registry). The rendered results will have \"Som\" with blue text
on yellow background, \"e t\" with blue text on orange background, and
\"ext\" with the default color on orange background.

::: sample-out
[Som]{style="background:yellow;color:blue;"}[e
t]{style="background:orange;color:blue;"}[ext]{style="background:orange;"}

Setting `h1.priority = 1;` would
cause `h1` to stack higher than `h2`, which would result in \"Some t\"
being blue on yellow, and \"ext\" being default color on orange.

::: sample-out
[Some
t]{style="background:yellow;color:blue;"}[ext]{style="background:orange;"}

#### 4.2.6. Highlight types

A [custom highlight](#custom-highlight)'s
[`type`](#dom-highlight-type) attribute is used by authors to specify the semantic
meaning of the highlight. This allows assistive technologies to include
this meaning when exposing the highlight to users.

A custom highlight will have a default type of
[`highlight`](#dom-highlighttype-highlight) if its
[`type`](#dom-highlight-type) attribute has not been explicitly set.

 Authors are advised to set a [custom
highlight](#custom-highlight)'s
[`type`](#dom-highlight-type) to
[`spelling-error`](#dom-highlighttype-spelling-error) when that [custom
highlight] is being used to emphasize
misspelled content. Authors are advised to set a [custom
highlight]'s
[`type`](#dom-highlight-type) to
[`grammar-error`](#dom-highlighttype-grammar-error) when that [custom
highlight] is being used to emphasize
content that is grammatically incorrect. For all other use cases
[`type`](#dom-highlight-type) is best left as
[`highlight`](#dom-highlighttype-highlight).

UAs should make [custom
highlight](#custom-highlight)s available to assistive technologies. When exposing a
highlight using a given platform accessibility API, UAs should expose
the semantic meaning of the highlight as specified by its
[`type`](#dom-highlight-type) attribute with as much specificity as possible for that
accessibility API.

 For example, if a platform accessibility API has the
capability to express spelling errors and grammar errors specifically,
then UAs is expected to use these capabilities to convey the semantics
for highlights with
[`spelling-error`](#dom-highlighttype-spelling-error) and
[`grammar-error`](#dom-highlighttype-grammar-error). If an accessibility API only has the capability to
express spelling errors, then UAs would be expected to convey both
highlights with
[`spelling-error`](#dom-highlighttype-spelling-error) and with
[`grammar-error`](#dom-highlighttype-grammar-error) using spelling error semantics. If an accessibility API
has support for expressing neither spelling errors nor grammar errors,
then UAs would expose all highlights as generic
[`highlight`](#dom-highlighttype-highlight) regardless of their actual
[`type`](#dom-highlight-type).

 This initial set of types was chosen because they are
expected to be popular use cases for Highlight API and there is some
existing support for expressing their semantics in platform
accessibility APIs today. Accessibility APIs currently don't have any
way to express the specific semantics of other expected Highlight API
use cases. More types could later be added to
[`HighlightType`](#enumdef-highlighttype) as accessibility APIs gain support for expressing
additional popular use cases of Highlight API.

## 5. Responding to Changes

### 5.1. Repaints

The addition or removal of a [custom
highlight](#custom-highlight) in the [highlight
registry](#highlight-registry), or of a
[range](https://dom.spec.whatwg.org/#concept-range) in a [registered](#registered) [custom highlight], must
cause the user agent to reevaluate the rendering, and to repaint if
appropriate.

The user agent must also repaint highlights as needed in response to
changes by the author to the
[`priority`](#dom-highlight-priority), or to the [boundary
points](https://dom.spec.whatwg.org/#concept-range-bp) of
[`Range`](https://dom.spec.whatwg.org/#range)s of a [registered](#registered) [custom
highlight](#custom-highlight).

This repaint is asynchronous, and the APIs mentioned above must not
block while waiting for the repaint to happen.

### 5.2. Range Updating and Invalidation

Authors can build [custom
highlights](#custom-highlight) using either
[`Range`](https://dom.spec.whatwg.org/#range)s or
[`StaticRange`](https://dom.spec.whatwg.org/#staticrange)s.

The resulting [custom
highlight](#custom-highlight) represents the same parts of the document, and can be
styled identically. However, the behavior is different in case the
underlying document is modified.

[`Range`](https://dom.spec.whatwg.org/#range)s are [live
ranges](https://dom.spec.whatwg.org/#concept-live-range). The user agent will adjust the [boundary
points](https://dom.spec.whatwg.org/#concept-range-bp) of
[`Range`](https://dom.spec.whatwg.org/#range)s in response to DOM changes overlapping the range or at
its boundary, and [repaint](#repaint) accordingly. [Boundary
points] of [live
ranges] can also be changed by the author.

On the other hand, the user agent must not adjust the [boundary
points](https://dom.spec.whatwg.org/#concept-range-bp) of
[`StaticRange`](https://dom.spec.whatwg.org/#staticrange)s in response to DOM changes, nor can they be modified
by the author after creation. The user agent is expected to store the
actual
[`StaticRange`](https://dom.spec.whatwg.org/#staticrange)s, rather than backing them up with live
[`Range`](https://dom.spec.whatwg.org/#range)s.

Updating all
[`Range`](https://dom.spec.whatwg.org/#range) objects as the DOM is modified has a significant
performance cost. Authors who intend to observe DOM changes and react to
them by adjusting or recreating the ranges in their [custom
highlights](#custom-highlight) are strongly encouraged to use
[`StaticRange`](https://dom.spec.whatwg.org/#staticrange)s in order to avoid this costly but unnecessary step.

Conversely, authors who use
[`StaticRange`](https://dom.spec.whatwg.org/#staticrange)s should observe and react to DOM changes, by discarding
stale
[ranges](https://dom.spec.whatwg.org/#concept-range) or [custom
highlights](#custom-highlight) and recreating new ones.

When computing how to render a document, if [start
node](https://dom.spec.whatwg.org/#concept-range-start-node) or [end
node](https://dom.spec.whatwg.org/#concept-range-end-node) of any
[range](https://dom.spec.whatwg.org/#concept-range) in the [highlight
registry](#highlight-registry) associated with that document's window refer to a
[`Node`](https://dom.spec.whatwg.org/#node) whose [shadow-including
root](https://dom.spec.whatwg.org/#concept-shadow-including-root) is not that document, the user agent must ignore that
[range]. If any
[`StaticRange`](https://dom.spec.whatwg.org/#staticrange) in the [highlight
registry] associated with that document's
window is not
[valid](https://dom.spec.whatwg.org/#staticrange-valid), the user agent must ignore that
[range].

## 6. Interacting with Custom Highlights

The
[`highlightsFromPoint`](#dom-highlightregistry-highlightsfrompoint)(`x`, `y`, `options`)
method allows developers to build scenarios involving user interaction
with [custom highlights](#custom-highlight). The method returns a
[sequence](https://webidl.spec.whatwg.org/#idl-sequence) containing
[`HighlightHitResult`](#dictdef-highlighthitresult) objects which encapsulate the [custom
highlights] and their
[ranges](https://dom.spec.whatwg.org/#concept-range) that are hit at a given `x`, `y`
coordinate. This sequence is ordered by descending order of
[priority](#priority) of its
[`HighlightHitResult`](#dictdef-highlighthitresult)'s [highlights]. By
default, [custom highlights] in a [shadow
tree](https://dom.spec.whatwg.org/#concept-shadow-tree) are not returned, but the developer has the possibility
to pass in an optional `options`
[dictionary](https://webidl.spec.whatwg.org/#dfn-dictionary) with a `shadowRoots` property containing a
[sequence] of
[`ShadowRoot`](https://dom.spec.whatwg.org/#shadowroot) objects. [Highlights]
contained within a [shadow tree] provided
in this way will be returned.

The following example shows a
way to use
[`highlightsFromPoint`](#dom-highlightregistry-highlightsfrompoint) to interact with mouse click
[events](https://dom.spec.whatwg.org/#concept-event).

```
<style>
 :root::highlight(foo) {
 background-color:yellow;
 }
 :root::highlight(bar) {
 color:red;
 }
</style>
<body>abcd
<script>
 document.addEventListener('click', (event) => {
 const mouseX = event.clientX;
 const mouseY = event.clientY;
 console.log(CSS.highlights.highlightsFromPoint(mouseX, mouseY));
 });

 let textNode = document.body.firstChild;
 let r1 = new Range();
 r1.setStart(textNode, 0);
 r1.setEnd(textNode, 2);
 let r2 = new Range();
 r2.setStart(textNode, 1);
 r2.setEnd(textNode, 2);
 let r3 = new Range();
 r3.setStart(textNode, 3);
 r3.setEnd(textNode, 4);

 let h1 = new Highlight(r1, r3);
 let h2 = new Highlight(r2);
 h1.priority = 1;
 h2.priority = 2;

 CSS.highlights.set("foo", h1);
 CSS.highlights.set("bar", h2);
</script>
```

The code above will display the following styled text, note that \"b\"
is affected by both
[highlights](#custom-highlight) `h1` and `h2`, whereas \"a\" and
\"d\" are only affected by `h1`:

[a]{style="background:yellow;"}[b]{style="background:yellow;color:red;"}c[d]{style="background:yellow;"}

In this example there's an [event
listener](https://dom.spec.whatwg.org/#concept-event-listener) set on click
[events](https://dom.spec.whatwg.org/#concept-event) that logs the [custom
highlights](#custom-highlight) and their ranges present at the point where the click
was made. The following
[sequences](https://webidl.spec.whatwg.org/#idl-sequence) are some examples of what will be printed to console
after a click:

- `[ HighlightHitResult {highlight: ``h1``, ranges: [``r1``]} ]`,
 if the user clicks on character \"a\". Note that only `r1`
 is included in the
 [`HighlightHitResult`](#dictdef-highlighthitresult) returned since that's the only range in
 `h1` that was hit.

- `[ HighlightHitResult {highlight: ``h2``, ranges: [``r2``]}, HighlightHitResult {highlight: ``h1``, ranges: [``r1``]} ]`,
 if the user clicks on character \"b\", as `h2` has higher
 priority than `h1`.

- ``, if the user clicks on character \"c\".

- `[ HighlightHitResult {highlight: ``h1``, ranges: [``r3``]} ]`,
 if the user clicks on character \"d\".

The method
[`highlightsFromPoint`](#dom-highlightregistry-highlightsfrompoint) is defined as part of the
[`HighlightRegistry`](#highlightregistry) interface as follows:

```
partial interface HighlightRegistry {
 sequence<HighlightHitResult> highlightsFromPoint(float x, float y, optional HighlightsFromPointOptions options = );
};

dictionary HighlightHitResult {
 Highlight highlight;
 sequence<AbstractRange> ranges;
};

dictionary HighlightsFromPointOptions {
 sequence<ShadowRoot> shadowRoots = ;
};
```

The
[`highlightsFromPoint(``x``, ``y``, ``options``)`]
method must return the result of running these steps:

1. If any of the following are true, return the empty
 [sequence](https://webidl.spec.whatwg.org/#idl-sequence):

 - `x` is negative

 - `y` is negative

 - `x` is greater than the
 [viewport](https://drafts.csswg.org/css2/#viewport%E2%91%A0) width excluding the size of a rendered scroll bar
 (if any)

 - `y` is greater than the
 [viewport](https://drafts.csswg.org/css2/#viewport%E2%91%A0) height excluding the size of a rendered scroll
 bar (if any)

 - The topmost
 [box](https://drafts.csswg.org/css-display-4/#box) in the
 [viewport](https://drafts.csswg.org/css2/#viewport%E2%91%A0) in paint order that would be a target for hit
 testing at coordinates `x`,`y` when applying
 the
 [transforms](https://drafts.csswg.org/cssom-view-1/#transforms) that apply to the descendants of the viewport,
 has an element associated to it that's in a [shadow
 tree](https://dom.spec.whatwg.org/#concept-shadow-tree) whose [shadow
 root](https://dom.spec.whatwg.org/#concept-element-shadow-root) is not [contained
 by](https://infra.spec.whatwg.org/#list-contain) `options`.`shadowRoots`.

2. Otherwise, let `results` be an empty
 [sequence](https://webidl.spec.whatwg.org/#idl-sequence).

3. For each [`Highlight`](#highlight) `highlight` in this
 [`HighlightRegistry`](#highlightregistry):

 1. Let `result` be a new
 [`HighlightHitResult`](#dictdef-highlighthitresult) with
 [`highlight`](#dom-highlighthitresult-highlight) set to `highlight`.

 2. For each
 [`AbstractRange`](https://dom.spec.whatwg.org/#abstractrange) `abstractRange` in
 `highlight`:

 1. If `abstractRange` is an
 [invalid](https://dom.spec.whatwg.org/#staticrange-valid)
 [`StaticRange`](https://dom.spec.whatwg.org/#staticrange), then
 [continue](https://infra.spec.whatwg.org/#iteration-continue).

 2. Let `range` be a new
 [`Range`](https://dom.spec.whatwg.org/#range) whose [start
 node](https://dom.spec.whatwg.org/#concept-range-start-node) and [end
 node](https://dom.spec.whatwg.org/#concept-range-end-node) are set to `abstractRange`'s
 [start node] and [end
 node] respectively, and
 [start
 offset](https://dom.spec.whatwg.org/#concept-range-start-offset) and [end
 offset](https://dom.spec.whatwg.org/#concept-range-end-offset) are set to `abstractRange`'s
 [start offset] and
 [end offset]
 respectively.

 3. If the coordinates `x`,`y` fall inside
 at least one of the
 [`DOMRect`](https://drafts.csswg.org/geometry-1/#domrect)s returned by calling
 [`getClientRects()`](https://drafts.csswg.org/cssom-view-1/#dom-range-getclientrects) on `range`, then append
 `abstractRange` to
 `result`.[`ranges`](#dom-highlighthitresult-ranges).

 The specifics of hit testing are out of
 scope of this specification and therefore the exact details
 of
 [`highlightsFromPoint()`](#dom-highlightregistry-highlightsfrompoint) are too. Hit testing will hopefully be
 defined in a future revision of CSS or HTML.

 3. If
 `result`.[`ranges`](#dom-highlighthitresult-ranges) is not empty, append `result` to
 `results`.

4. Sort `results` by descending order of
 [priority](#priority) of its
 [`HighlightHitResult`](#dictdef-highlighthitresult)s\'
 [`highlight`](#dom-highlighthitresult-highlight) attributes.

5. Return `results`.

## 7. Event Handling

Section on Events TBD, based on
https://github.com/MicrosoftEdge/MSEdgeExplainers/blob/master/highlight/events-explainer.md

should custom highlights have a
dedicated event handling mechanism, or should that be added to
pseudo-elements in general?

::: non-normative
## [ Appendix A. Privacy Considerations]
*This section is non-normative*.

This specification is not thought to introduce any new privacy concern.
Anyone suspecting that this is not accurate is encouraged to get in
touch with the CSS Working Group or the co-editors.

## [ Appendix B. Security Considerations]
*This section is non-normative*.

This specification is not thought to introduce any new security concern.
Anyone suspecting that this is not accurate is encouraged to get in
touch with the CSS Working Group or the co-editors.

::: non-normative
## [ Appendix C. Acknowledgements]
*This section is non-normative*.

Acknowledge people (other than editors)
who deserve credit for this.

::: non-normative
## [ Appendix D. Changes]
*This section is non-normative*.

### [ Changes since the [15 December 2021 Working Draft](https://www.w3.org/TR/2020/WD-css-highlight-api-1-20211215/)]
In addition to various editorial improvements and minor tweaks, the main
changes are:

- Added a
 [`highlightsFromPoint`](#dom-highlightregistry-highlightsfrompoint) method to
 [`HighlightRegistry`](#highlightregistry). (See [Issue
 7513](https://github.com/w3c/csswg-drafts/pull/7513))

- Specified that highlight repainting has to be done asynchronously.
 (See [Issue 6987](https://github.com/w3c/csswg-drafts/pull/6987))

- Clarify that UAs cannot specify paired default highlight colors for
 custom highlights. (See [Issue
 6665](https://github.com/w3c/csswg-drafts/pull/6665))

- Clarify that there is no restriction on custom highlights crossing
 containment boundaries. (See [Issue
 4598](https://github.com/w3c/csswg-drafts/issues/4598))

- Added an I18N warning about placement of
 [range](https://dom.spec.whatwg.org/#concept-range) endpoints in the middle of a
 [grapheme](https://w3c.github.io/i18n-glossary/#dfn-grapheme) or [supplementary
 character](https://w3c.github.io/i18n-glossary/#dfn-supplementary-code-point).

### [ Changes since the [8 December 2020 Working Draft](https://www.w3.org/TR/2020/WD-css-highlight-api-1-20201208/)]
In addition to various editorial improvements and minor tweaks, the main
changes are:

- Renamed `HighlightsRegister` to
 [`HighlightRegistry`](#highlightregistry)

- Removed the redundant `add()` method from
 [`HighlightRegistry`](#highlightregistry). (See [Issue
 6092](https://github.com/w3c/csswg-drafts/pull/6092))

- Make custom highlight overlays stack below native highlight overlays.
 (See [Issue 4595](https://github.com/w3c/csswg-drafts/pull/4595))

- Handle highlight priority with integers rather than floats. (See
 [Issue 4592](https://github.com/w3c/csswg-drafts/pull/4592))

- Define the default value for highlight priority to be 0. (See [Issue
 6136](https://github.com/w3c/csswg-drafts/pull/6136))

- Made HighlightRegistry maplike (rather than setlike) and remove `name`
 property from Highlight. (See [Issue
 5910](https://github.com/w3c/csswg-drafts/pull/5910))

- Clarified that ranges from the wrong window are not painted. (See
 [Issue 6417](https://github.com/w3c/csswg-drafts/pull/6417))

- Specify that custom highlights have no UA styles. (See [Issue
 6375](https://github.com/w3c/csswg-drafts/pull/6375))

- Deferred to the
 [\[DOM\]](#biblio-dom "DOM Standard")
 specification for range invalidation (See [Issue
 4597](https://github.com/w3c/csswg-drafts/pull/4597))

- Added a
 [`type`](#dom-highlight-type) attribute to
 [`Highlight`](#highlight)
 to give clearer semantics to different highlights, in support of
 exposing highlights to accessibility tools. (See [Issue
 6498](https://github.com/w3c/csswg-drafts/pull/6498))

### [ Changes since the [22 October 2020 Working Draft](https://www.w3.org/TR/2020/WD-css-highlight-api-1-20201022/)]
There have been only editorial changes since the [22 October 2020
Working
Draft](https://www.w3.org/TR/2020/WD-css-highlight-api-1-20201022/); see
[diffs](https://services.w3.org/htmldiff?doc1=https%3A%2F%2Fwww.w3.org%2FTR%2F2020%2FWD-css-highlight-api-1-20201022%2F&doc2=https%3A%2F%2Fwww.w3.org%2FTR%2Fcss-highlight-api-1%2F).
