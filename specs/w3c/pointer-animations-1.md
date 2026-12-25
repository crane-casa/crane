## 1. Introduction

This specification defines mechanisms for driving the progress of an
animation based on the pointer position's progress over a specified
range. These [pointer-driven animations] use a timeline based on the
pointer position, and are based on length, rather than time. In this way
they operate similarly to, and share similar concepts with
[scroll-driven
animations](https://www.w3.org/TR/scroll-animations-1/#scroll-driven-animations). This module provides both an imperative API building
on the Web Animations API as well as a declarative API building on CSS
Animations.
[\[CSS-ANIMATIONS-2\]](#biblio-css-animations-2 "CSS Animations Level 2")
[\[WEB-ANIMATIONS-1\]](#biblio-web-animations-1 "Web Animations")

### 1.1. Relationship to other specifications

Web Animations
[\[WEB-ANIMATIONS-1\]](#biblio-web-animations-1 "Web Animations")
defines an abstract conceptual model for animations on the Web platform,
with elements of the model including
[animations](https://www.w3.org/TR/web-animations-1/#concept-animation) and their
[timelines](https://www.w3.org/TR/web-animations-1/#timeline), and associated programming interfaces. This
specification extends the Web Animations model by defining [pointer
progress
timelines](#pointer-progress-timelines) and allowing them to drive progress in
[animations] to create [pointer-driven
animations](#pointer-driven-animations).

This specification introduces both programming interfaces for
interacting with these concepts, as well as CSS properties that apply
these concepts to CSS Animations
[\[CSS-ANIMATIONS-1\]](#biblio-css-animations-1 "CSS Animations Level 1").
To the extent the behavior of these CSS properties is described in terms
of the programming interfaces, [User
agents](https://infra.spec.whatwg.org/#user-agent) that do not support scripting may still conform to this
specification by implementing the CSS features to behave as if the
underlying programming interfaces were in place.

This specification was derived from, and inspired by the concepts and
features introduced in the Scroll-Driven Animations module
[\[SCROLL-ANIMATIONS-1\]](#biblio-scroll-animations-1 "Scroll-driven Animations")
for specifying progress-based timelines and animations.

Like most operations in CSS besides
[selector](https://www.w3.org/TR/selectors-4/#selector) matching, features in this specification operate over
the [flattened element
tree](https://drafts.csswg.org/css-shadow-1/#flat-tree).

### 1.2. Value Definitions

This specification follows the [CSS property definition
conventions](https://www.w3.org/TR/CSS2/about.html#property-defs) from
[\[CSS2\]](#biblio-css2 "Cascading Style Sheets Level 2 Revision 1 (CSS 2.1) Specification")
using the [value definition
syntax](https://www.w3.org/TR/css-values-3/#value-defs) from
[\[CSS-VALUES-3\]](#biblio-css-values-3 "CSS Values and Units Module Level 3").
Value types not defined in this specification are defined in CSS Values
& Units
[\[CSS-VALUES-3\]](#biblio-css-values-3 "CSS Values and Units Module Level 3").
Combination with other CSS modules may expand the definitions of these
value types.

In addition to the property-specific values listed in their definitions,
all properties defined in this specification also accept the [CSS-wide
keywords](https://www.w3.org/TR/css-values-4/#css-wide-keywords) as their property value. For readability they have not
been repeated explicitly.

## 2. Pointer Progress Timelines

[Pointer progress timelines] are timelines linked to progress
in the pointer position over an element's [principal
box](https://www.w3.org/TR/css-display-4/#principal-box) along a particular axis.

The [pointer range] is the size of the element's [principal
box](https://www.w3.org/TR/css-display-4/#principal-box) along the axis of the [pointer progress
timeline](#pointer-progress-timelines).

The [pointer offset] is the position of the pointer relative to the start of the
element's [pointer range](#pointer-range), as defined by
[`offsetX`](https://www.w3.org/TR/cssom-view-1/#dom-mouseevent-offsetx) and
[`offsetY`](https://www.w3.org/TR/cssom-view-1/#dom-mouseevent-offsety) in
[\[CSSOM-VIEW-1\]](#biblio-cssom-view-1 "CSSOM View Module").
The startmost [pointer offset](#pointer-offset) represents 0% progress and the endmost [pointer
offset] represents 100% progress.

[Pointer progress
timelines](#pointer-progress-timelines) can be referenced in
[animation-timeline](https://www.w3.org/TR/css-animations-2/#propdef-animation-timeline) anonymously using the
[pointer()](#funcdef-pointer) [functional
notation](https://www.w3.org/TR/css-values-4/#functional-notation) or by name (see [Scroll-driven Animations § 4.2 Named
Timeline Scoping and
Lookup](https://www.w3.org/TR/scroll-animations-1/#timeline-scoping))
after declaring them using the
[pointer-timeline](#propdef-pointer-timeline) properties. In the Web Animations
API, they can be represented anonymously by a
[`PointerTimeline`](#pointertimeline) object.

### 2.1. Pointer Progress Timeline Ranges

[pointer progress
timelines](#pointer-progress-timelines) define the following [named timeline
ranges](https://www.w3.org/TR/scroll-animations-1/#named-timeline-range):

[fill]
: Represents the full range of the [pointer progress
 timeline](#pointer-progress-timelines):
 - 0% progress represents the pointer position over the
 [start](https://www.w3.org/TR/css-writing-modes-4/#start) [padding
 edge](https://www.w3.org/TR/css-box-4/#padding-edge) of the element's [principal
 box](https://www.w3.org/TR/css-display-4/#principal-box).

 - 100% progress represents the pointer position over the
 [end](https://www.w3.org/TR/css-writing-modes-4/#end) [padding
 edge](https://www.w3.org/TR/css-box-4/#padding-edge) of the element's [principal
 box](https://www.w3.org/TR/css-display-4/#principal-box).

[fit]
: Represents a range that is the same size as
 [fill](#valdef-animation-timeline-range-fill), but its points of 0% and 100% progress are
 offset according to the value of
 [animation-range-center](#propdef-animation-range-center) property, so that the point of
 50% progress remains at the center of the range.

[cover]
: Represents the largest possible range of the [pointer progress
 timeline](#pointer-progress-timelines) that fully covers the element's [principal
 box](https://www.w3.org/TR/css-display-4/#principal-box) according to the value of
 [animation-range-center](#propdef-animation-range-center) property as follows:
 - If the distance between the point of 50% progress and the
 element's
 [start](https://www.w3.org/TR/css-writing-modes-4/#start) [padding
 edge](https://www.w3.org/TR/css-box-4/#padding-edge) is greater than the distance between the point of
 50% progress and the element's
 [end](https://www.w3.org/TR/css-writing-modes-4/#end) [padding edge], then the
 0% progress point is at the element's [start]
 [padding edge], and the 100% progress
 point is at the same distance from the 50% progress point on the
 opposite side.

 - Otherwise, the 100% progress point is at the element's
 [end](https://www.w3.org/TR/css-writing-modes-4/#end) [padding
 edge](https://www.w3.org/TR/css-box-4/#padding-edge), and the 0% progress point is at the same
 distance from the 50% progress point on the opposite side.

[contain]
: Represents the largest possible range that is fully contained within
 the element's [principal
 box](https://www.w3.org/TR/css-display-4/#principal-box) according to the value of
 [animation-range-center](#propdef-animation-range-center) property as follows:
 - If the distance between the point of 50% progress and the
 element's
 [start](https://www.w3.org/TR/css-writing-modes-4/#start) [padding
 edge](https://www.w3.org/TR/css-box-4/#padding-edge) is smaller than the distance between the point of
 50% progress and the element's
 [end](https://www.w3.org/TR/css-writing-modes-4/#end) [padding edge], then the
 0% progress point is at the element's [start]
 [padding edge], and the 100% progress
 point is at the same distance from the 50% progress point on the
 opposite side.

 - Otherwise, the 100% progress point is at the element's
 [end](https://www.w3.org/TR/css-writing-modes-4/#end) [padding
 edge](https://www.w3.org/TR/css-box-4/#padding-edge), and the 0% progress point is at the same
 distance from the 50% progress point on the opposite side.

Insert diagrams.

In all cases, the [writing
mode](https://www.w3.org/TR/css-writing-modes-4/#writing-mode) used to resolve the
[start](https://www.w3.org/TR/css-writing-modes-4/#start) and
[end](https://www.w3.org/TR/css-writing-modes-4/#end) sides is the [writing mode] of
the relevant [principal
box](https://www.w3.org/TR/css-display-4/#principal-box). [Transforms](https://www.w3.org/TR/css-transforms/)
are ignored, but
[relative](https://www.w3.org/TR/CSS2/visuren.html#x34) and
[absolute](https://www.w3.org/TR/css-position-3/#absolute-position) positioning are accounted for.

[\[CSS-POSITION-3\]](#biblio-css-position-3 "CSS Positioned Layout Module Level 3")
[\[CSS-TRANSFORMS-1\]](#biblio-css-transforms-1 "CSS Transforms Module Level 1")

### 2.2. Calculating Progress for a Pointer Progress Timeline

Progress (the [current
time](https://www.w3.org/TR/web-animations-1/#timeline-current-time)) for a [pointer progress
timeline](#pointer-progress-timelines) is calculated as:
[`pointer offset`](#pointer-offset) ÷
[`pointer range`](#pointer-range)

If the 0% position and 100% position coincide (i.e. the denominator in
the [current
time](https://www.w3.org/TR/web-animations-1/#timeline-current-time) formula is zero), the timeline is
[inactive](https://www.w3.org/TR/web-animations-1/#inactive-timeline).

### 2.3. Anonymous Pointer Progress Timelines

#### 2.3.1. The [pointer() notation]
The [pointer()] functional notation can be used as a
[\<single-animation-timeline\>](https://www.w3.org/TR/css-animations-2/#typedef-single-animation-timeline) value in
[animation-timeline](https://www.w3.org/TR/css-animations-2/#propdef-animation-timeline) and specifies a [pointer progress
timeline](#pointer-progress-timelines). Its syntax is

``` prod
<pointer()> = pointer( [ <source> || <axis> ]? )
<axis> = block | inline | x | y
<source> = root | nearest | self
```

By default, [pointer()](#funcdef-pointer) references the [inline
axis](https://www.w3.org/TR/css-writing-modes-4/#inline-axis) of the element's own [pointer
range](#pointer-range). Its
arguments modify this lookup as follows:

[block]
: Specifies to use the measure of progress along the [block
 axis](https://www.w3.org/TR/css-writing-modes-4/#block-axis) of the [pointer
 range](#pointer-range).

[inline]
: Specifies to use the measure of progress along the [inline
 axis](https://www.w3.org/TR/css-writing-modes-4/#inline-axis) of the [pointer
 range](#pointer-range).
 (Default.)

[x]
: Specifies to use the measure of progress along the [horizontal
 axis](https://www.w3.org/TR/css-writing-modes-4/#x-axis) of the [pointer
 range](#pointer-range).

[y]
: Specifies to use the measure of progress along the [vertical
 axis](https://www.w3.org/TR/css-writing-modes-4/#y-axis) of the [pointer
 range](#pointer-range).

[self]
: Specifies to use the element's own [principal
 box](https://www.w3.org/TR/css-display-4/#principal-box) as the [pointer
 range](#pointer-range).
 (Default.)

[nearest]
: Specifies to use the nearest element's [parent
 box](https://www.w3.org/TR/css-display-4/#css-parent-box) as the [pointer
 range](#pointer-range).

[root]
: Specifies to use the root element's [principal
 box](https://www.w3.org/TR/css-display-4/#principal-box) as the [pointer
 range](#pointer-range).

Each use of [pointer()](#funcdef-pointer) corresponds to its own instance of
[`PointerTimeline`](#pointertimeline) in the Web Animations API, even if multiple elements
use [pointer()] to refer to the same
[pointer range](#pointer-range) with the same arguments.

#### 2.3.2. The [`PointerTimeline` Interface]
```
enum PointerAxis {
 "block",
 "inline",
 "x",
 "y"
};

dictionary PointerTimelineOptions {
 Element? source;
 PointerAxis axis = "block";
};

[Exposed=Window]
interface PointerTimeline : AnimationTimeline {
 constructor(optional PointerTimelineOptions options = );
 readonly attribute Element? source;
 readonly attribute PointerAxis axis;
};
```

A [`PointerTimeline`](#pointertimeline) is an
[`AnimationTimeline`](https://www.w3.org/TR/web-animations-1/#animationtimeline) that represents a [pointer progress
timeline](#pointer-progress-timelines). It can be passed to the
[`Animation`](https://www.w3.org/TR/web-animations-1/#animation) constructor or the
[`animate()`](https://www.w3.org/TR/web-animations-2/#dom-animatable-animate) method to link the animation to a [pointer progress
timeline].

[`source`], of type [Element](https://dom.spec.whatwg.org/#element), readonly, nullable

: The element whose [pointer
 offset](#pointer-offset)
 drives the progress of the timeline.

[`axis`], of type [PointerAxis](#enumdef-pointeraxis), readonly

: The axis that drives the progress of the timeline. See value
 definitions for [\<axis\>](#typedef-axis), above.

Inherited attributes:

[`currentTime`](https://www.w3.org/TR/web-animations-1/#dom-animationtimeline-currenttime) (inherited from [`AnimationTimeline`](https://www.w3.org/TR/web-animations-1/#animationtimeline))

: Represents the pointer progress of the [pointer
 range](#pointer-range) as
 a percentage CSSUnitValue, with 0% representing its startmost
 [pointer offset](#pointer-offset). Null when the timeline is
 [inactive](https://www.w3.org/TR/web-animations-1/#inactive-timeline).

<!-- -->

[`PointerTimeline(options)`]

: Creates a new
 [`PointerTimeline`](#pointertimeline) object using the following procedure:

 1. Let `timeline` be the new
 [`PointerTimeline`](#pointertimeline) object.

 2. Set the
 [`source`](#dom-pointertimeline-source) of `timeline` to:

 If the `source` member of `options` is present,

 : The `source` member of `options`.

 Otherwise,

 : The [root
 element](https://www.w3.org/TR/css-display-4/#root-element).

 3. Set the
 [`axis`](#dom-pointertimeline-axis) property of `timeline` to the
 corresponding value from `options`.

If the
[`source`](#dom-pointertimeline-source) of a
[`PointerTimeline`](#pointertimeline) is an element whose [principal
box](https://www.w3.org/TR/css-display-4/#principal-box) does not exist then the
[`PointerTimeline`](#pointertimeline) is
[inactive](https://www.w3.org/TR/web-animations-1/#inactive-timeline).

The values of
[`source`](#dom-pointertimeline-source) and
[`currentTime`](https://www.w3.org/TR/web-animations-1/#dom-animationtimeline-currenttime) are both computed when either is requested or updated.

### 2.4. Named Pointer Progress Timelines

[Pointer progress
timelines](#pointer-progress-timelines) can also be defined declaratively and then referenced
by name by elements within the name's scope (see [Scroll-driven
Animations § 4.2 Named Timeline Scoping and
Lookup](https://www.w3.org/TR/scroll-animations-1/#timeline-scoping)).

Such [named pointer progress
timelines] are declared in the [coordinated value
list](https://www.w3.org/TR/css-values-4/#coordinated-value-list) constructed from the [pointer-timeline-\*]
properties, which form a [coordinating list property
group](https://www.w3.org/TR/css-values-4/#coordinating-list-property) with
[pointer-timeline-name](#propdef-pointer-timeline-name) as the [coordinating list base
property](https://www.w3.org/TR/css-values-4/#coordinating-list-base-property). See [CSS Values 4 § A Coordinating List-Valued
Properties](https://www.w3.org/TR/css-values-4/#linked-properties).

#### 2.4.1. Naming a Pointer Progress Timeline: the [pointer-timeline-name property]
Name:

[pointer-timeline-name]

[Value:](https://www.w3.org/TR/css-values/#value-defs)

\[ none
[\|](https://www.w3.org/TR/css-values-4/#comb-one)
[\<dashed-ident\>](https://www.w3.org/TR/css-values-4/#typedef-dashed-ident)
\][\#](https://www.w3.org/TR/css-values-4/#mult-comma)

[Initial:](https://www.w3.org/TR/css-cascade/#initial-values)

none

[Applies to:](https://www.w3.org/TR/css-cascade/#applies-to)

[all
elements](https://www.w3.org/TR/css-pseudo/#generated-content "Includes ::before and ::after pseudo-elements.")

[Inherited:](https://www.w3.org/TR/css-cascade/#inherited-property)

no

[Percentages:](https://www.w3.org/TR/css-values/#percentages)

n/a

[Computed value:](https://www.w3.org/TR/css-cascade/#computed)

the keyword [none] or a list of [CSS
identifiers](https://www.w3.org/TR/css-values-4/#css-css-identifier)

[Canonical order:](https://www.w3.org/TR/cssom/#serializing-css-values)

per grammar

[Animation type:](https://www.w3.org/TR/web-animations/#animation-type)

not animatable

Specifies names for the [named pointer progress
timelines](#named-pointer-progress-timelines) associated with this element.

#### 2.4.2. Axis of a Pointer Progress Timeline: the [pointer-timeline-axis property]
Name:

[pointer-timeline-axis]

[Value:](https://www.w3.org/TR/css-values/#value-defs)

\[ block
[\|](https://www.w3.org/TR/css-values-4/#comb-one) inline [\|] x
[\|] y
\][\#](https://www.w3.org/TR/css-values-4/#mult-comma)

[Initial:](https://www.w3.org/TR/css-cascade/#initial-values)

block

[Applies to:](https://www.w3.org/TR/css-cascade/#applies-to)

[all
elements](https://www.w3.org/TR/css-pseudo/#generated-content "Includes ::before and ::after pseudo-elements.")

[Inherited:](https://www.w3.org/TR/css-cascade/#inherited-property)

no

[Percentages:](https://www.w3.org/TR/css-values/#percentages)

n/a

[Computed value:](https://www.w3.org/TR/css-cascade/#computed)

a list of the keywords specified

[Canonical order:](https://www.w3.org/TR/cssom/#serializing-css-values)

per grammar

[Animation type:](https://www.w3.org/TR/web-animations/#animation-type)

not animatable

Specifies the axis of any [named pointer progress
timelines](#named-pointer-progress-timelines) derived from this element's [principal
box](https://www.w3.org/TR/css-display-4/#principal-box). If this element's [principal
box] does not exist, then the corresponding
[named pointer progress
timeline] is
[inactive](https://www.w3.org/TR/web-animations-1/#inactive-timeline).

Values are as defined for
[pointer()](#funcdef-pointer).

#### 2.4.3. Pointer Timeline Shorthand: the [pointer-timeline shorthand]
Name:

[pointer-timeline]

[Value:](https://www.w3.org/TR/css-values/#value-defs)

\[
[\<\'pointer-timeline-name\'\>](#propdef-pointer-timeline-name)
[\<\'pointer-timeline-axis\'\>](#propdef-pointer-timeline-axis)[?](https://www.w3.org/TR/css-values-4/#mult-opt)
\][\#](https://www.w3.org/TR/css-values-4/#mult-comma)

[Initial:](https://www.w3.org/TR/css-cascade/#initial-values)

see individual properties

[Applies to:](https://www.w3.org/TR/css-cascade/#applies-to)

[all
elements](https://www.w3.org/TR/css-pseudo/#generated-content "Includes ::before and ::after pseudo-elements.")

[Inherited:](https://www.w3.org/TR/css-cascade/#inherited-property)

see individual properties

[Percentages:](https://www.w3.org/TR/css-values/#percentages)

see individual properties

[Computed value:](https://www.w3.org/TR/css-cascade/#computed)

see individual properties

[Animation type:](https://www.w3.org/TR/web-animations/#animation-type)

see individual properties

[Canonical order:](https://www.w3.org/TR/cssom/#serializing-css-values)

per grammar

This property is a
[shorthand](https://www.w3.org/TR/css-cascade-5/#shorthand-property) for setting
[pointer-timeline-name](#propdef-pointer-timeline-name) and
[pointer-timeline-axis](#propdef-pointer-timeline-axis) in a single declaration.

## 3. Privacy Considerations

There are no known privacy impacts of the features in this
specification.

## 4. Security Considerations

There are no known security impacts of the features in this
specification.

## [Appendix A: Animation Range Centering]
This section should move to
CSS-ANIMATIONS-2 and WEB-ANIMATIONS-2.

The section [Scroll-driven Animations §  Attaching Animations to
Timeline
Ranges](https://www.w3.org/TR/scroll-animations-1/#named-range-animation-declaration)
introduces the concept of attaching a set of animation keyframes to an
[animation attachment
range](https://www.w3.org/TR/scroll-animations-1/#animation-attachment-range), which creates a single linear range of progress for
the animation.

Pointer-driven animations adds a new ability, to set the focal point -
the point of 50% progress - of the animation to a specific point, rather
than the default center of the [animation attachment
range](https://www.w3.org/TR/scroll-animations-1/#animation-attachment-range), which can be done using the
[animation-range-center](#propdef-animation-range-center) property.

The [animation range center subject] is the element whose
[principal
box](https://www.w3.org/TR/css-display-4/#principal-box) is the range relative to which the center of the active
range is calculated, and is represented by the
[[\<timeline-range-center-subject\>](#typedef-timeline-range-center-subject)] value type, which indicates a
[CSS
identifier](https://www.w3.org/TR/css-values-4/#css-css-identifier) representing one of the following:

[source]
: The element whose [pointer
 offset](#pointer-offset)
 drives the progress of the timeline.

[target]
: The element to which the animation is applied.

The point of 50% progress can be smaller than the 0% progress point or
larger than the 100% progress point. In such cases, the [animation
attachment
range](https://www.w3.org/TR/scroll-animations-1/#animation-attachment-range) is cut off at the 50% progress point.

### [Specifying an Animation's Timeline Range Center: the [animation-range-center](#propdef-animation-range-center) property]
Name:

[animation-range-center]

[Value:](https://www.w3.org/TR/css-values/#value-defs)

\[ normal
[\|](https://www.w3.org/TR/css-values-4/#comb-one) \[
[\<length-percentage\>](https://www.w3.org/TR/css-values-4/#typedef-length-percentage) [\|]
[\<timeline-range-center-subject\>](#typedef-timeline-range-center-subject)
[\<length-percentage\>][?](https://www.w3.org/TR/css-values-4/#mult-opt) \]
\][\#](https://www.w3.org/TR/css-values-4/#mult-comma)

[Initial:](https://www.w3.org/TR/css-cascade/#initial-values)

normal

[Applies to:](https://www.w3.org/TR/css-cascade/#applies-to)

[all
elements](https://www.w3.org/TR/css-pseudo/#generated-content "Includes ::before and ::after pseudo-elements.")

[Inherited:](https://www.w3.org/TR/css-cascade/#inherited-property)

no

[Percentages:](https://www.w3.org/TR/css-values/#percentages)

relative to the corresponding dimension of the specified timeline range
center subject, else relative to the start of the [animation attachment
range](https://www.w3.org/TR/scroll-animations-1/#animation-attachment-range)

[Computed value:](https://www.w3.org/TR/css-cascade/#computed)

list, each item either the keyword
[normal](#valdef-animation-range-center-normal) or a timeline range center subject and a
length-percentage value

[Canonical order:](https://www.w3.org/TR/cssom/#serializing-css-values)

per grammar

[Animation type:](https://www.w3.org/TR/web-animations/#animation-type)

not animatable

Specifies the center point of the [animations's attachment
range](https://www.w3.org/TR/scroll-animations-1/#animation-attachment-range), i.e. where the 50% progress point of the animations's
range is.

Values have the following meanings:

[normal]
: The 50% progress point of the animation's [active
 interval](https://www.w3.org/TR/web-animations-1/#active-interval) is at the center of the [animation attachment
 range](https://www.w3.org/TR/scroll-animations-1/#animation-attachment-range).

[[\<length-percentage\>](https://www.w3.org/TR/css-values-4/#typedef-length-percentage)]
: The 50% progress point of the animation's [active
 interval](https://www.w3.org/TR/web-animations-1/#active-interval) is at the specified point on the
 [timeline](https://www.w3.org/TR/web-animations-1/#timeline) measuring from the start of the [animation
 attachment
 range](https://www.w3.org/TR/scroll-animations-1/#animation-attachment-range). Percentages are relative to the size of the
 [animation attachment range].

[[\<timeline-range-center-subject\>](#typedef-timeline-range-center-subject) [\<length-percentage\>](https://www.w3.org/TR/css-values-4/#typedef-length-percentage)?]
: The 50% progress point of the animation's [active
 interval](https://www.w3.org/TR/web-animations-1/#active-interval) is at the specified point relative to the
 [start](https://www.w3.org/TR/css-writing-modes-4/#start) [padding
 edge](https://www.w3.org/TR/css-box-4/#padding-edge) of the specified [animation range center
 subject](#animation-range-center-subject)'s [principal
 box](https://www.w3.org/TR/css-display-4/#principal-box). If the
 [\<length-percentage\>](https://www.w3.org/TR/css-values-4/#typedef-length-percentage) is omitted, it defaults to 50%.
