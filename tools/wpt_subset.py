#!/usr/bin/env python3
"""Generate the Crane 0.1 WPT worklist from the upstream manifest.

THE GOAL IS WEB SPEC CONFORMANCE, NOT COMPATIBILITY WITH ANY ONE FRAMEWORK.

Crane is a general-purpose browser engine. The target is everything a headless
browser engine can run, with rendering and layout as the single deliberate
exclusion. A framework's test suite - React's, or anything else's - is a way to
VERIFY that, never a way to scope it. "Framework X does not use this" is not a
reason to leave something out, and was mistakenly used as one in an earlier
revision of this file.

The 0.1 target is a SLICE of several specs, not a set of whole directories, so
the in-scope allowlist in tests/wpt_runner/config.zig is too coarse to express
it. This emits a path worklist the runner consumes directly:

    python3 tools/wpt_subset.py
    zig build wpt -- --from-file=tests/wpt_0_1_worklist.txt

Every entry below carries the reason it is in or out. When something is added,
add the reason too - a bare path list rots into folklore within a month.

Who changes it (the user, 2026-11-01): the integrator adds any file that meets
the scope line - in a merged or ratified spec, shipped by at least one browser,
not tentative, and asserting no geometry - and removes any listed file that turns
out not to meet it, without asking first, reporting the headline change. Files
that do not fit the line cleanly go to the user. "Asserting no geometry" was for
an engine without a layout. Crane has one since December 2026 (GitHub #53), and a
file that asks where something is belongs in the list like any other, unless it
needs what the layout has not yet: those stand at the end of EXCLUDE, each with
what it needs.

Scope decisions this encodes (updated 2026-10-22):
  * Headless. No iOS build. WPT compliance gates the iOS move.
  * A file blocks when its harness is not OK or its nonempty subtest set has
    no passes (tools/wpt_progress.py gate_status).
  * Style parsing, cascade, computed values and CSSOM are in scope, and what
    script asks of the layout, the check-layout tests of its directories
    among it. The tests of paint (reftests) and hardware APIs are out.
  * Custom elements fully supported.
  * iframe per spec, minus rendering.
  * All networking through libcurl, cookie store included.
"""
import argparse
import json
import collections
import os
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MANIFEST = os.path.join(REPO, 'tests', 'wpt', 'MANIFEST.json')
WORKLIST = os.path.join(REPO, 'tests', 'wpt_0_1_worklist.txt')
CRASHTEST_WORKLIST = os.path.join(REPO, 'tests', 'wpt_0_1_crashtests.txt')

# Prefix -> why it is in. Checked in order; first match wins.
INCLUDE = [
    # Tentative-named files inside approved groups d, f and e: NOT included
    # (the user, 2026-10-22: tentative tests wait until a spec settles or a
    # browser ships the feature, like group a). The two blanket tentative
    # exclusions below apply to them.

    # --- Core DOM. ---------------------------------------------------------
    ('dom/nodes/',            'node tree, attributes, createElement'),
    ('dom/events/',           'event dispatch: capture, bubble, propagation, listener options'),
    ('dom/ranges/',           'Range and selection'),
    ('dom/collections/',      'HTMLCollection'),
    ('dom/lists/',            'DOMTokenList / classList'),
    ('dom/abort/',            'AbortController, required by fetch'),
    ('dom/traversal/',        'NodeIterator / TreeWalker'),
    ('dom/idlharness',        'interface shape conformance'),
    ('dom/interface-objects', 'interface shape conformance'),

    # --- Custom elements, full support. ------------------------------------
    ('custom-elements/',      'full support; registry, reactions, upgrades, is='),

    # --- HTML DOM and parsing. ---------------------------------------------
    ('html/dom/',             'Document/Element interfaces, attribute reflection'),
    ('html/syntax/',          'HTML parsing'),
    ('html/the-xhtml-syntax/', 'XHTML parsing and named character references'),
    # In since December 2026: its files ask what the style sheet of 15.3 gives an element, how large it is and where, which the layout says
    # (GitHub #53, #512, #1432, #1732).
    ('html/rendering/', 'the Rendering section of HTML: the user agent\'s style sheet, sizes that attributes give, tables, fieldsets, fields, pictures and drawings'),
    ('html/interaction/focus/', 'focus, autofocus and sequential navigation; the tentative files that depend on a grid or a visual order are out below'),
    ('html/semantics/interactive-elements/', 'dialog, details and summary'),

    # --- Accessibility and MathML DOM (rows 111/112, 2026-10-21). ------------
    ('accname/',              'accessible-name computation from DOM and style'),
    ('html-aam/',             'HTML accessible names and semantic roles'),
    ('wai-aria/',             'ARIA reflection, roles and accessibility tree properties'),
    # Lane a11y1's survey (the integrator, 2026-11-24 7:27 AM ET: "add ALL 12"): the computed role and
    # label files outside these three directories, by the scope line (merged spec, at least one browser
    # ships, not tentative, no geometry). wpt.fyi Chrome 158.0.8127.36 / Firefox 160.0.1 / Safari 27.2,
    # Crane main 187de50e1 at its WPT pin: core-aam roles-contextual 7/8 8/8 8/8, Crane 8/8; dpub-aam
    # roles 39/39 39/39 0/39, Crane 37/39; graphics-aria 3/3 0/3 3/3, Crane 3/3; svg-aam
    # comp_host_language_label 18/18 x3, Crane 10/18; comp_label 4/4 x3, Crane 4/4; comp_labelledby 9/9 x3,
    # Crane 8/9; roles 4/4 x3, Crane 0/4; roles-generic 9/9 x3, Crane 9/9; css-display
    # display-contents-role-and-label 112/112 x3, Crane 111/112; popover-minimum-role 2/2 2/2 0/2, Crane 0/2.
    # Crane's 18 failures there (and html-aam/table-roles.html el-th-in-row) are the red list of the
    # role-unification batch (roadmap); the accname alt_counter files are follows-majority
    # (tools/wpt_gate_exemptions.txt).
    ('core-aam/role/roles-contextual.html', 'computed roles in context (Core-AAM)'),
    ('dpub-aam/role/roles.html', 'DPUB-ARIA computed roles'),
    ('graphics-aria/graphics-roles.html', 'WAI-ARIA Graphics computed roles'),
    ('svg-aam/name/', 'SVG accessible names (SVG-AAM): comp_host_language_label, comp_label, comp_labelledby'),
    ('svg-aam/role/', 'SVG computed roles (SVG-AAM): roles, roles-generic'),
    ('css/css-display/accessibility/display-contents-role-and-label.html',
     'display: contents keeps an element\'s role and label (computed role and label, no box)'),
    ('html/semantics/popovers/popover-minimum-role.html',
     'a popover\'s minimum role (HTML-AAM): computed role only; the rest of html/semantics/popovers/ stays out'),
    ('html/canvas/', 'how wide a text is in a canvas\'s font: the files that EXCLUSION_EXCEPTIONS names (#1442)'),
    ('mathml/relations/html5-tree/', 'MathML DOM integration, focus, hyperlinks and attributes; no MathML layout'),
    ('svg/struct/scripted/autofocus-attribute.svg', 'autofocus on an SVG element (row 111)'),
    # SVG 2 (#1096, #721; [ruling parse2-88]): every file that two of the three browsers pass whole, those that block
    # among them, each kind with its issue. The files that fewer pass are excluded one by one below, with what each
    # browser passes. The .tentative. names are SMIL's on `d` and textPath's `path`, which the browsers that pass them
    # ship; each is here by its path, to waive the tentative rule alone.
    ('svg/animations/animate-path-animation-Ll-Vv-Hh.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-animation-Mm-Aa-Z.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-animation-Qq-Tt.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-animation-cC-sS-inverse.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-animation-lL-vV-hH-inverse.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-animation-mM-aA-Z-inverse.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-animation-qQ-tT-inverse.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-by-animation-accumulate.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-by-animation-additive.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-by-animation.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-from-by-animation-empty-by.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-from-by-animation-empty-from.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-from-by-animation-mismatch.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-from-to-animation-additive.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-from-to-animation-both-empty.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-from-to-animation-empty-from.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-from-to-animation-empty-to.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-from-to-animation-mismatch-diff-seg-counts.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-from-to-animation-mismatch-same-seg-count.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-to-animation-empty-base.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/animate-path-to-animation.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/repeatcount-numeric-limit.tentative.svg', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/animations/svgpath-animation-1.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/coordinate-systems/viewBox-invalid-attribute-baseval.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/path/parsing/path-length-invalid.tentative.svg', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/text/scripted/textpath-path-attr-smil.tentative.html', 'SVG 2 and SMIL: two browsers pass it whole'),
    ('svg/', 'SVG 2: elements, attributes, animation, drawings\' matrices, boxes and points, scripts and links; no pixels'),

    # --- Style system, not box construction (the user, 2026-10-20). ---------
    ('css/css-syntax/',       'CSS tokenization and declaration/rule parsing'),
    ('css/cssom/',            'CSSOM rules, stylesheets and resolved style; what needs a grid or a box in a line is out below'),
    ('css/selectors/',        'selector syntax, matching and style invalidation'),
    ('css/compositing/parsing/', 'compositing property syntax and computed values, not compositing pixels'),
    ('css/css-align/parsing/', 'alignment property syntax and computed values, not alignment layout'),
    ('css/css-anchor-position/parsing/', 'anchor property syntax and computed values, not anchor geometry'),
    ('css/css-animations/parsing/', 'animation property syntax and computed values'),
    ('css/css-backgrounds/parsing/', 'background property syntax and computed values, not painting'),
    ('css/css-box/parsing/', 'box property syntax and computed values'),
    ('css/css-break/parsing/', 'fragmentation property syntax and computed values, not pagination'),
    ('css/css-cascade/parsing/', 'cascade property syntax'),
    ('css/css-color-adjust/parsing/', 'color adjustment property syntax and computed values'),
    ('css/css-color-adjust/inheritance.html', 'color adjustment property inheritance (lane forcedcolors1)'),
    ('css/css-color-adjust/animation/', 'color adjustment non-interpolable animation behavior (lane forcedcolors1)'),
    ('css/css-color/parsing/', 'color parsing, computation and serialization'),
    ('css/css-contain/content-visibility/parsing/', 'content-visibility property syntax and computed values'),
    ('css/css-contain/parsing/', 'containment property syntax and computed values, not layout'),
    ('css/css-content/parsing/', 'generated-content property syntax and computed values'),
    ('css/css-display/parsing/', 'display property syntax and computed values, not box generation'),
    ('css/css-flexbox/parsing/', 'flex property syntax and computed values, not flex layout'),
    ('css/css-flexbox/getcomputedstyle/', 'flex computed keywords, factors and percentages without laying out flex items'),
    ('css/css-fonts/parsing/', 'font property syntax and computed values, not glyph metrics'),
    ('css/css-forced-color-adjust/parsing/', 'forced color property syntax and computed values'),
    ('css/css-forced-color-adjust/inheritance.html', 'forced-color-adjust inheritance (lane forcedcolors1)'),
    # Lane icon2 (main's ruling icon2-1, 2026-11-29): CSS Color Adjustment 1 section 3's forced colors
    # mode, getComputedStyle/computedStyleMap only (the 15 testharness files; the rest of the directory
    # is reftests). Chrome and Firefox ship forced colors. WPT's CI never turns forced colors on, so
    # every browser fails the files that assume it (wpt.fyi stable 2026-11-28: 12 files 0 passing in
    # all three); Crane runs WPT the same way (production configuration only).
    ('forced-colors-mode/', 'CSS Color Adjustment 1 forced colors mode, computed and resolved values (lane icon2)'),
    ('css/css-forms/parsing/', 'form appearance property syntax and computed values'),
    ('css/css-gaps/parsing/', 'gap property syntax and computed values, not layout'),
    ('css/css-grid/parsing/', 'grid property syntax and computed values, not grid layout'),
    ('css/css-images/parsing/', 'image value syntax and serialization, not decoding or painting'),
    ('css/css-inline/parsing/', 'inline property syntax and computed values, not line boxes'),
    ('css/css-inline/text-box-trim/parsing/', 'text-box property syntax and computed values, not font metrics'),
    ('css/css-lists/parsing/', 'list property syntax and computed values, not marker painting'),
    ('css/css-logical/parsing/', 'logical property syntax and computed values'),
    ('css/css-masking/parsing/', 'mask property syntax and computed values, not masking pixels'),
    ('css/css-multicol/parsing/', 'column property syntax and computed values, not multicolumn layout'),
    ('css/css-overflow/parsing/', 'overflow property syntax and computed values, not scrolling'),
    ('css/css-overscroll-behavior/parsing/', 'overscroll property syntax and computed values'),
    ('css/css-page/parsing/', 'page descriptor syntax and computed values, not printing'),
    ('css/css-paint-api/parsing/', 'paint() value parsing, not paint worklet execution'),
    ('css/css-position/parsing/', 'position property syntax and computed values, not box coordinates'),
    ('css/css-pseudo/parsing/', 'pseudo-element property syntax and computed values'),
    ('css/css-rhythm/parsing/', 'rhythm property syntax and computed values, not line layout'),
    ('css/css-rhythm/computedstyle/inline-level-replaced-elements-not-affected-by-block-step-size.html', 'the margins of the pictures and controls in a line; no text is measured'),
    ('css/css-ruby/parsing/', 'ruby property syntax and computed values, not ruby layout'),
    ('css/css-scroll-anchoring/parsing/', 'scroll anchoring property syntax and computed values'),
    ('css/css-scroll-snap/parsing/', 'scroll snap property syntax and computed values, not scroll behavior'),
    ('css/css-scroll-snap/scroll-initial-target/parsing/', 'scroll-initial-target property syntax and computed values'),
    ('css/css-shapes/parsing/', 'shape value syntax and computed values, not shape geometry'),
    ('css/css-size-adjust/parsing/', 'text size adjustment property syntax and computed values'),
    ('css/css-sizing/aspect-ratio/parsing/', 'aspect-ratio property syntax and computed values, not sizing'),
    ('css/css-sizing/contain-intrinsic-size/parsing/', 'intrinsic-size property syntax and computed values'),
    ('css/css-sizing/parsing/', 'sizing property syntax and computed values'),
    ('css/css-sizing/responsive-iframe/parsing/', 'responsive-iframe property syntax and computed values'),
    ('css/css-tables/parsing/', 'table property syntax and computed values, not table layout'),
    ('css/css-text-decor/parsing/', 'text decoration property syntax and computed values'),
    ('css/css-text-decor/text-shadow/parsing/', 'text-shadow syntax and computed values'),
    ('css/css-text/parsing/', 'text property syntax and computed values, not shaping'),
    ('css/css-transforms/parsing/', 'transform property syntax and computed values'),
    ('css/css-transitions/parsing/', 'transition property syntax and computed values'),
    # CSS Transitions 2 @starting-style (the integrator, 2026-11-14, lane sel1
    # batch 1, with the feature): all three browsers ship it (wpt.fyi 2358bd4835:
    # Chrome 157, Firefox 160 and Safari 27.2 pass these files, Safari 0/2 on the
    # revert-layer one and 1/6 on after-change-style-inherited). Not
    # starting-style-size-container.html (its @starting-style sits in a size
    # @container query: the container's laid-out width, geometry) and not
    # starting-style-first-letter-crash.html (a crashtest, no subtests). The rest
    # of css/css-transitions/ is queued as a worklist expansion of the animation
    # area.
    ('css/css-transitions/starting-style-adjustment.html', 'CSS Transitions 2 @starting-style; all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-transitions/starting-style-cascade.html', 'CSS Transitions 2 @starting-style; all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-transitions/starting-style-name-defining-rules.html', 'CSS Transitions 2 @starting-style; all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-transitions/starting-style-revert-layer-cascade.html', 'CSS Transitions 2 @starting-style; all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-transitions/starting-style-rule-basic.html', 'CSS Transitions 2 @starting-style; all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-transitions/starting-style-rule-none.html', 'CSS Transitions 2 @starting-style; all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-transitions/starting-style-rule-pseudo-elements.html', 'CSS Transitions 2 @starting-style; all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-transitions/idlharness-2.html', 'CSS Transitions 2 @starting-style (CSSStartingStyleRule, CSSTransition IDL); all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-transitions/after-change-style-inherited.html', 'CSS Transitions 2 @starting-style (it stays out of the after-change style); all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-cascade/scope-starting-style.html', 'CSS Transitions 2 @starting-style inside @scope; all three browsers ship it; added by lane sel1 with the feature'),
    ('css/css-typed-om/the-stylepropertymap/computed/', 'typed computed style values, not box geometry'),
    ('css/css-ui/parsing/', 'UI property syntax and computed values, not native widgets'),
    ('css/css-view-transitions/parsing/', 'view transition property syntax and computed values, not screenshots'),
    ('css/css-viewport/zoom/parsing/', 'zoom property syntax and computed values, not zoomed geometry'),
    ('css/css-will-change/parsing/', 'will-change property syntax and computed values'),
    ('css/css-writing-modes/parsing/', 'writing mode property syntax and computed values, not text layout'),
    ('css/cssom-view/parsing/', 'CSSOM View property syntax and computed values, not geometry APIs'),
    ('css/cssom-view/Element-currentCSSZoom.html', 'the zooms of an element and of those around it, multiplied: no geometry (#223)'),
    ('css/filter-effects/parsing/', 'filter value syntax and computed values, not pixel filters'),
    # Whole directories, now that the layout has the boxes that their files ask for (GitHub #53, #512, #513, #1326;
    # December 2026), by the user's line of 2026-11-01: a ratified specification that at least one browser ships.
    # What no browser passes any of is out by name at the end of EXCLUDE, and so is a file that asks a pixel. The
    # parsing/ entries above count theirs first.
    ('css/CSS2/', 'CSS 2: blocks, lines, floats, margins, tables and positioned boxes, and the computed values of its properties'),
    ('css/css-align/', 'alignment in blocks, flex containers and grids, and of absolutely positioned boxes: where the boxes are'),
    ('css/css-backgrounds/', 'borders, radii and backgrounds: their animations and what script reads of them, no pixels'),
    ('css/css-break/', 'boxes that are broken into columns: their rectangles and what is at a point'),
    ('css/css-contain/', 'containment and content-visibility: sizes, focus, events and what is skipped'),
    ('css/css-content/', 'the content of pseudo-elements'),
    ('css/css-display/', 'display and what it makes of a box, its focus and its text'),
    ('css/css-flexbox/', 'flex layout: where the items are'),
    ('css/css-grid/', 'grid layout: where the items and the tracks are, and what getComputedStyle() says of the tracks'),
    ('css/css-inline/', 'lines: baselines, initial letters and the trim of a text box'),
    ('css/css-lists/', 'counters and markers'),
    ('css/css-masking/', 'masks and clip paths: their animations, and what is under a pointer'),
    ('css/css-multicol/', 'columns: where the pieces of the boxes in them are, and what is under a pointer'),
    ('css/css-overflow/', 'how far a box is scrolled, what it clips, line-clamp, scroll markers and buttons'),
    ('css/css-position/', 'positioned and sticky boxes: where they are'),
    ('css/css-scroll-snap/', 'scroll snap: where a box comes to rest when it is scrolled, and where it stays when what is in it changes (GitHub #1656)'),
    ('css/css-shapes/', 'shapes: their animations and where a line ends beside one'),
    ('css/css-sizing/', 'sizes: ratios, the keywords of a size, contain-intrinsic-size'),
    ('css/css-tables/', 'tables: where their cells are'),
    ('css/css-text/', 'where a line of text ends, white space and hyphens'),
    ('css/css-transforms/', 'transforms: matrices, rectangles and what is under a pointer'),
    ('css/css-ui/', 'outlines, cursors, carets, resize and appearance'),
    ('css/css-values/', 'units, functions and references'),
    ('css/css-writing-modes/', 'writing modes: what a size and an offset are of'),
    ('css/cssom-view/', 'CSSOM View: rectangles, scroll positions, what is at a point'),
    ('css/filter-effects/', 'filters: their animations and computed values, no pixels'),
    ('css/mediaqueries/', 'media queries, matchMedia() and the changes that a list hears of'),
    ('css/motion/parsing/', 'motion path syntax and computed values, not motion geometry'),
    ('css/css-color/computed-color.html', 'computed color serialization'),
    ('css/css-easing/timing-functions-syntax-computed.html', 'computed easing function syntax'),
    ('css/css-images/cross-fade-computed-value.html', 'computed cross-fade image serialization'),
    ('css/css-images/image-set/image-set-computed.sub.html', 'computed image-set URLs and resolution serialization'),
    ('css/css-images/image-orientation/image-orientation-from-image-computed-style.html', 'image-orientation computed keyword'),
    ('css/css-images/image-orientation/image-orientation-none-computed-style.html', 'image-orientation computed keyword'),
    # CSS Variables and the Properties and Values API, whole directories (the
    # user, 2026-10-25, lane vars1): every testharness file, with
    # the animations and transitions.
    ('css/css-variables/', 'custom properties, var() substitution, cycles and CSSOM serialization'),
    ('css/css-properties-values-api/', 'registered custom properties: @property, registerProperty, typed computation'),
    # The user, 2026-10-29 ("yes add web-animations to 0.1"): Web Animations Level 1
    # (CSS WG Working Draft 2023-06-05, shipped by Chrome, Firefox and Safari) - the
    # Animation/KeyframeEffect API, the timing model, keyframe and effect combination,
    # responsive animations. Its tentative files (animation-trigger/, scroll-timeline)
    # stay out by the blanket tentative rule.
    ('web-animations/', 'Web Animations: the animation API, timing model and effect values'),
    ('scroll-animations/', 'animations that the scrolling drives: scroll and view progress timelines, their names and ranges (GitHub #1657)'),
    # The user, 2026-10-25: typed attr() files for Codex row 122's attr() work.
    # Not attr-invalidation-after-view-transition.html or the four
    # attr-security-animation/transition files: they need view transitions
    # or an animation engine, which the user deferred.
    ('css/css-values/attr-IACVT.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-all-types.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-argument-grammar.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-container-style-query.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-css-wide-keywords.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-cycle.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-invalidation-after-stylesheet-change.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-invalidation.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-length-specified.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-null-namespace.xhtml', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-pseudo-elem-invalidation-2.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-pseudo-elem-invalidation.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-pseudo-element-originating.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-revert-rule.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-security-if.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-security.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    ('css/css-values/attr-universal-selector.html', 'typed attr() substitution, its taint and invalidation (row 122)'),
    # The user, 2026-10-25: if() files for Codex row 123's if() work. Not
    # if-media-invalidation.html (it resizes an iframe: geometry) or
    # if-range-with-attr-crash.html (a crashtest with no subtests).
    ('css/css-values/if-conditionals.html', 'if() conditional substitution, its cycles and invalidation (row 123)'),
    ('css/css-values/if-cycle.html', 'if() conditional substitution, its cycles and invalidation (row 123)'),
    ('css/css-values/if-function-revert-rule.html', 'if() conditional substitution, its cycles and invalidation (row 123)'),
    ('css/css-values/if-initial-unregistered.html', 'if() conditional substitution, its cycles and invalidation (row 123)'),
    ('css/css-values/if-invalidation.html', 'if() conditional substitution, its cycles and invalidation (row 123)'),
    ('css/css-values/if-style-invalidation.html', 'if() conditional substitution, its cycles and invalidation (row 123)'),
    ('css/css-values/if-supports-quirks.html', 'if() conditional substitution, its cycles and invalidation (row 123)'),
    ('css/css-values/acos-asin-atan-atan2-computed.html', 'inverse trigonometric CSS value computation'),
    ('css/css-values/calc-infinity-nan-computed.html', 'CSS numeric infinity and NaN computation'),
    ('css/css-values/clamp-color-computed.html', 'clamping computed color channels'),
    ('css/css-values/clamp-integer-computed.html', 'clamping computed integer values'),
    ('css/css-values/clamp-length-computed.html', 'computed length math before percentage resolution'),
    ('css/css-values/hypot-pow-sqrt-computed.html', 'CSS numeric math function computation'),
    ('css/css-values/ident-function-computed.html', 'computed custom identifier construction'),
    ('css/css-values/minmax-angle-computed.html', 'computed min/max angles'),
    ('css/css-values/minmax-integer-computed.html', 'computed min/max integers'),
    ('css/css-values/minmax-length-computed.html', 'computed min/max absolute and font-relative lengths'),
    ('css/css-values/minmax-number-computed.html', 'computed min/max numbers'),
    ('css/css-values/minmax-time-computed.html', 'computed min/max time values'),
    ('css/css-values/progress-computed.html', 'computed numeric progress ratios'),
    ('css/css-values/random-item-computed.html', 'computed random item substitution and value-sharing semantics'),
    ('css/css-values/round-mod-rem-computed.html', 'computed rounding, modulus and remainder'),
    ('css/css-values/signs-abs-computed.html', 'computed signs and absolute values'),
    ('css/css-values/sin-cos-tan-computed.html', 'computed trigonometric functions'),
    ('css/css-values/calc-size/interpolate-size-computed.html', 'computed interpolate-size keyword'),
    ('css/css-values/urls/url-request-modifiers-computed.sub.html', 'computed URL request modifier serialization'),
    # test_math_used reads margin-left in the two files with percentages: they are of the width of the
    # containing block, which the layout answers since December 2026.
    ('css/css-values/minmax-length-percent-computed.html', 'min/max of lengths and percentages, of the width of the containing block'),
    ('css/css-values/minmax-percentage-computed.html', 'min/max of percentages, of the width of the containing block'),

    # --- CSS outside parsing directories (proposal group f, row 114 Q10). --
    # Reviewed by assertions and helpers, not inferred from file names.
    # Mixed files retain functional assertions; geometry cases are listed
    # separately in the proposal evidence. No layout worklets or pixels.
    ('css/CSS2/floats/computed-float-position-absolute.html', 'CSS2 computed style and inheritance; no rendered box assertions'),
    ('css/compositing/mix-blend-mode/mix-blend-mode-parsing.html', 'compositing syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-align-content-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-align-content-002.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-align-content-003.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-align-content-004.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-align-content-005.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-justify-content-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-justify-content-002.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-justify-content-003.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-justify-content-004.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/content-distribution/parse-justify-content-005.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-align-items-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-align-items-002.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-align-items-003.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-align-items-004.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-align-items-005.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-justify-items-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-justify-items-002.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-justify-items-003.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-justify-items-004.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-justify-items-005.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/parse-justify-items-006.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/default-alignment/shorthand-serialization-001.html', 'align value or rule serialization; no rendered boxes'),
    ('css/css-align/flow-start-and-end-serialization.html', 'align value or rule serialization; no rendered boxes'),
    ('css/css-align/gaps/column-gap-parsing-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/gaps/gap-normal-computed-001.html', 'align computed style and inheritance; no rendered box assertions'),
    ('css/css-align/gaps/gap-parsing-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/gaps/gap-parsing-002.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/gaps/grid-column-gap-parsing-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/gaps/grid-gap-parsing-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/gaps/grid-row-gap-parsing-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/gaps/row-gap-parsing-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-align-self-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-align-self-002.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-align-self-003.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-align-self-004.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-align-self-005.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-justify-self-001.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-justify-self-002.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-justify-self-003.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-justify-self-004.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-align/self-alignment/parse-justify-self-005.html', 'align syntax and value parsing outside the parsing directory'),
    ('css/css-anchor-position/anchor-parse-invalid.html', 'anchor position syntax and value parsing outside the parsing directory'),
    ('css/css-anchor-position/anchor-parse-valid.html', 'anchor position syntax and value parsing outside the parsing directory'),
    ('css/css-anchor-position/anchor-size-parse-invalid.html', 'anchor position syntax and value parsing outside the parsing directory'),
    ('css/css-anchor-position/anchor-size-parse-valid.html', 'anchor position syntax and value parsing outside the parsing directory'),
    ('css/css-anchor-position/at-position-try-parse.html', 'anchor position style value object and CSSOM behavior'),
    ('css/css-anchor-position/container-queries/at-container-anchored-parsing-any.html', 'anchor position syntax and value parsing outside the parsing directory'),
    ('css/css-anchor-position/container-queries/at-container-anchored-parsing.html', 'anchor position syntax and value parsing outside the parsing directory'),
    ('css/css-anchor-position/container-queries/at-container-anchored-serialization.html', 'anchor position value or rule serialization; no rendered boxes'),
    ('css/css-anchor-position/container-queries/container-type-anchored-computed.html', 'anchor position computed style and inheritance; no rendered box assertions'),
    ('css/css-anchor-position/container-queries/container-type-anchored-parsing.html', 'anchor position syntax and value parsing outside the parsing directory'),
    ('css/css-anchor-position/position-area-computed-insets.html', 'anchor position computed style and inheritance; no rendered box assertions'),
    ('css/css-anchor-position/position-area-computed.html', 'anchor position computed style and inheritance; no rendered box assertions'),
    ('css/css-anchor-position/position-area-parsing.html', 'anchor position syntax and value parsing outside the parsing directory'),
    ('css/css-animations/computed-style-animation-parsing.html', 'animations syntax and value parsing outside the parsing directory'),
    ('css/css-animations/style-animation-parsing.html', 'animations syntax and value parsing outside the parsing directory'),
    ('css/css-backgrounds/border-width-computed.html', 'backgrounds computed style and inheritance; no rendered box assertions'),
    ('css/css-borders/border-shape/border-shape-ignore-radius-computed.html', 'borders computed style and inheritance; no rendered box assertions'),
    ('css/css-borders/corner-shape/corner-block-start-computed.html', 'borders computed style and inheritance; no rendered box assertions'),
    ('css/css-borders/corner-shape/corner-computed.html', 'borders computed style and inheritance; no rendered box assertions'),
    ('css/css-borders/corner-shape/corner-shape-computed.html', 'borders computed style and inheritance; no rendered box assertions'),
    ('css/css-borders/corner-shape/corner-top-computed.html', 'borders computed style and inheritance; no rendered box assertions'),
    ('css/css-borders/corner-shape/corner-top-left-computed.html', 'borders computed style and inheritance; no rendered box assertions'),
    ('css/css-box/margin-trim/computed-margin-values/block-container-style-change-triggers-layout-block.html', 'the margins that a box is laid out with; no text is measured'),
    ('css/css-box/margin-trim/margin-trim-computed-value.html', 'margin resolved values with mixed measured trimming assertions'),
    ('css/css-cascade/at-scope-parsing.html', 'cascade syntax and value parsing outside the parsing directory'),
    ('css/css-cascade/all-prop-revert-', 'what the keywords that roll back compute to, for every property; computed style only (GitHub #2164)'),
    ('css/css-cascade/duplicate-stylesheets.html', 'the same sheet many times, with layers and without; computed style only (GitHub #2164)'),
    ('css/css-cascade/presentational-hints-rollback.html', 'what the keywords roll back to with an attribute that is a style; computed style only (GitHub #2166)'),
    ('css/css-cascade/revert-layer-008.html', 'revert-layer starts a transition; computed style only (GitHub #2166)'),
    ('css/css-cascade/revert-rule-', 'what revert-rule rolls back to; computed style only (GitHub #2164)'),
    ('css/css-cascade/revert-val-', 'what revert rolls back to; computed style only (GitHub #2166)'),
    ('css/css-color/color-mix-currentcolor-visited-getcomputedstyle.html', 'color computed style and inheritance; no rendered box assertions'),
    ('css/css-color/relative-currentcolor-visited-getcomputedstyle.html', 'color computed style and inheritance; no rendered box assertions'),
    ('css/css-color-hdr/computed.html', 'color hdr computed style and inheritance; no rendered box assertions'),
    ('css/css-color-hdr/parsing.html', 'color hdr syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/at-supports-at-rule-serialization.html', 'conditional value or rule serialization; no rendered boxes'),
    ('css/css-conditional/container-queries/at-container-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/container-queries/at-container-serialization.html', 'conditional value or rule serialization; no rendered boxes'),
    ('css/css-conditional/container-queries/at-container-style-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/container-queries/at-container-style-serialization.html', 'conditional value or rule serialization; no rendered boxes'),
    ('css/css-conditional/container-queries/container-computed.html', 'conditional computed style and inheritance; no rendered box assertions'),
    ('css/css-conditional/container-queries/container-name-computed.html', 'conditional computed style and inheritance; no rendered box assertions'),
    ('css/css-conditional/container-queries/container-name-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/container-queries/container-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/container-queries/container-type-computed.html', 'conditional computed style and inheritance; no rendered box assertions'),
    ('css/css-conditional/container-queries/container-type-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/container-queries/scroll-state/at-container-scrollable-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/container-queries/scroll-state/at-container-scrollable-serialization.html', 'conditional value or rule serialization; no rendered boxes'),
    ('css/css-conditional/container-queries/scroll-state/at-container-scrolled-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/container-queries/scroll-state/at-container-scrolled-serialization.html', 'conditional value or rule serialization; no rendered boxes'),
    ('css/css-conditional/container-queries/scroll-state/at-container-snapped-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/container-queries/scroll-state/at-container-snapped-serialization.html', 'conditional value or rule serialization; no rendered boxes'),
    ('css/css-conditional/container-queries/scroll-state/at-container-stuck-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/container-queries/scroll-state/at-container-stuck-serialization.html', 'conditional value or rule serialization; no rendered boxes'),
    ('css/css-conditional/container-queries/scroll-state/container-type-scroll-state-computed.html', 'conditional computed style and inheritance; no rendered box assertions'),
    ('css/css-conditional/container-queries/scroll-state/container-type-scroll-state-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-conditional/js/CSS-supports-details-content-pseudo-parsing.html', 'conditional syntax and value parsing outside the parsing directory'),
    ('css/css-contain/content-visibility/document-element-computed-style.html', 'contain computed style and inheritance; no rendered box assertions'),
    ('css/css-content/computed-value.html', 'content computed style and inheritance; no rendered box assertions'),
    ('css/css-display/display-contents-computed-style.html', 'display computed style and inheritance; no rendered box assertions'),
    ('css/css-display/display-contents-parsing-001.html', 'display syntax and value parsing outside the parsing directory'),
    ('css/css-env/env-parsing.html', 'env syntax and value parsing outside the parsing directory'),
    # The user, 2026-10-25 (lane vars1 Q5): env() substitution files, not
    # tentative and no rendered boxes.
    ('css/css-env/env-fallback-substitution.html', 'env() fallback substitution in custom properties; computed values only'),
    ('css/css-env/env-revert-rule.html', 'env() fallback CSS-wide keyword after substitution; computed values only'),
    ('css/css-flexbox/balance/flex-line-count-computed.html', 'flexbox computed style and inheritance; no rendered box assertions'),
    ('css/css-flexbox/balance/flex-wrap-computed.html', 'flexbox computed style and inheritance; no rendered box assertions'),
    ('css/css-fonts/font-feature-settings-serialization-001.html', 'fonts value or rule serialization; no rendered boxes'),
    ('css/css-fonts/font-shorthand-serialization-001.html', 'fonts value or rule serialization; no rendered boxes'),
    ('css/css-fonts/font-shorthand-serialization-font-stretch.html', 'fonts value or rule serialization; no rendered boxes'),
    ('css/css-fonts/font-shorthand-serialization-prevention.html', 'fonts value or rule serialization; no rendered boxes'),
    ('css/css-fonts/font-size-computed-keyword.html', 'fonts computed style and inheritance; no rendered box assertions'),
    ('css/css-fonts/font-size-computed-no-child.html', 'fonts computed style and inheritance; no rendered box assertions'),
    ('css/css-fonts/font-size-computed.html', 'font-size computation and inheritance, with one mixed used percentage-width case'),
    ('css/css-fonts/font-variant-alternates-parsing.html', 'fonts syntax and value parsing outside the parsing directory'),
    ('css/css-fonts/font-variation-settings-serialization-001.html', 'fonts value or rule serialization; no rendered boxes'),
    ('css/css-fonts/font-variation-settings-serialization-002.html', 'fonts value or rule serialization; no rendered boxes'),
    ('css/css-fonts/test_font_family_parsing.html', 'fonts syntax and value parsing outside the parsing directory'),
    ('css/css-fonts/test_font_feature_values_parsing.html', 'fonts syntax and value parsing outside the parsing directory'),
    ('css/css-fonts/variations/font-parse-numeric-stretch-style-weight.html', 'fonts syntax and value parsing outside the parsing directory'),
    ('css/css-fonts/variations/font-style-parsing.html', 'fonts syntax and value parsing outside the parsing directory'),
    ('css/css-fonts/variations/font-weight-parsing.html', 'fonts syntax and value parsing outside the parsing directory'),
    ('css/css-forms/input-file-base-appearance-computed.html', 'forms computed style and inheritance; no rendered box assertions'),
    ('css/css-forms/input-text-base-appearance-computed-style.html', 'forms computed style and inheritance; no rendered box assertions'),
    ('css/css-grid/computed-grid-column.html', 'grid computed style and inheritance; no rendered box assertions'),
    ('css/css-grid/grid-lanes/grid-lanes-grid-template-columns-computed-withcontent.html', 'grid-lanes track serialization with mixed used-track geometry assertions'),
    ('css/css-grid/grid-model/grid-computed-value-display-floated-items-001.html', 'grid computed style and inheritance; no rendered box assertions'),
    ('css/css-grid/subgrid/grid-template-computed-invalid-subgrid.html', 'grid computed style and inheritance; no rendered box assertions'),
    ('css/css-grid/subgrid/grid-template-computed-nogrid.html', 'grid computed style and inheritance; no rendered box assertions'),
    ('css/css-highlight-api/highlight-pseudo-computed.html', 'highlight api computed style and inheritance; no rendered box assertions'),
    ('css/css-highlight-api/highlight-pseudo-from-font-computed.html', 'highlight api computed style and inheritance; no rendered box assertions'),
    ('css/css-highlight-api/highlight-pseudo-parsing.html', 'highlight api syntax and value parsing outside the parsing directory'),
    ('css/css-images/gradient/color-stops-parsing.html', 'images syntax and value parsing outside the parsing directory'),
    ('css/css-images/image-set/image-set-parsing.html', 'images syntax and value parsing outside the parsing directory'),
    ('css/css-images/object-view-box-parsing.html', 'images syntax and value parsing outside the parsing directory'),
    ('css/css-inline/baseline-source/baseline-source-computed.html', 'inline computed style and inheritance; no rendered box assertions'),
    ('css/css-inline/initial-letter/initial-letter-computed.html', 'inline computed style and inheritance; no rendered box assertions'),
    ('css/css-layout-api/computed-style-layout-function.https.html', 'layout() display value parsing and serialization; no layout worklet executes'),
    ('css/css-link-params/link-parameters-computed.html', 'link params computed style and inheritance; no rendered box assertions'),
    ('css/css-lists/li-counter-increment-computed-style.html', 'lists computed style and inheritance; no rendered box assertions'),
    ('css/css-mixins/functions/at-function-parsing.html', 'mixins syntax and value parsing outside the parsing directory'),
    ('css/css-mixins/functions/dashed-function-parsing.html', 'mixins syntax and value parsing outside the parsing directory'),
    # css/css-mixins/mixins/mixin-parsing.html left (the integrator, 2026-11-12 03:21 UTC; the 11-01 scope
    # line): @mixin/@apply (CSS Mixins 1 draft) ships in no browser - wpt.fyi stable Chrome 0/29, Firefox
    # 0/29, Safari 0/29, Chrome behind a flag only. Revisit when an engine ships @mixin.
    ('css/css-multicol/zero-column-width-computed-style.html', 'multicol computed style and inheritance; no rendered box assertions'),
    ('css/css-nesting/parsing.html', 'nesting syntax and value parsing outside the parsing directory'),
    ('css/css-overflow/column-creates-computed-style.html', 'overflow computed style and inheritance; no rendered box assertions'),
    ('css/css-overflow/column-updates-computed-style.html', 'overflow computed style and inheritance; no rendered box assertions'),
    ('css/css-parser-api/idlharness.html', 'CSS Parser API IDL shape; WICG draft and shipping status flagged for approval'),
    ('css/css-position/backdrop-inherit-computed.html', 'position computed style and inheritance; no rendered box assertions'),
    ('css/css-position/overlay/overlay-computed.html', 'position computed style and inheritance; no rendered box assertions'),
    ('css/css-position/sticky/position-sticky-parsing.html', 'position syntax and value parsing outside the parsing directory'),
    ('css/css-pseudo/highlight-cascade/highlight-currentcolor-computed-inheritance.html', 'pseudo computed style and inheritance; no rendered box assertions'),
    ('css/css-pseudo/highlight-cascade/highlight-currentcolor-computed-visited.html', 'pseudo computed style and inheritance; no rendered box assertions'),
    ('css/css-pseudo/highlight-cascade/highlight-currentcolor-computed.html', 'pseudo computed style and inheritance; no rendered box assertions'),
    ('css/css-pseudo/highlight-cascade/highlight-pseudos-computed.html', 'pseudo computed style and inheritance; no rendered box assertions'),
    ('css/css-pseudo/highlight-cascade/highlight-pseudos-inheritance-computed-001.html', 'pseudo computed style and inheritance; no rendered box assertions'),
    ('css/css-pseudo/highlight-cascade/highlight-pseudos-visited-computed-001.html', 'pseudo computed style and inheritance; no rendered box assertions'),
    ('css/css-pseudo/marker-computed-content.html', 'pseudo computed style and inheritance; no rendered box assertions'),
    ('css/css-pseudo/marker-display-computed.html', 'pseudo computed style and inheritance; no rendered box assertions'),
    ('css/css-pseudo/marker-variable-computed-style.html', 'pseudo computed style and inheritance; no rendered box assertions'),
    ('css/css-scrollbars/scrollbar-color-parsing.html', 'scrollbars syntax and value parsing outside the parsing directory'),
    ('css/css-scrollbars/scrollbar-width-parsing.html', 'scrollbars syntax and value parsing outside the parsing directory'),
    ('css/css-shadow/host-context-parsing.html', 'shadow syntax and value parsing outside the parsing directory'),
    ('css/css-shadow/host-parsing.html', 'shadow syntax and value parsing outside the parsing directory'),
    ('css/css-shadow/part/serialization.html', 'shadow value or rule serialization; no rendered boxes'),
    # The user, 2026-10-25: ::part() forwarding through exportparts for Codex row 122
    # (computed colors only; not invalidation-part-pseudo.html, which needs pointer hit-testing).
    ('css/css-shadow/part/simple-forward.html', '::part() forwarding through exportparts and its invalidation (row 122)'),
    ('css/css-shadow/part/simple-forward-shorthand.html', '::part() forwarding through exportparts and its invalidation (row 122)'),
    ('css/css-shadow/part/double-forward.html', '::part() forwarding through exportparts and its invalidation (row 122)'),
    ('css/css-shadow/part/exportparts-multiple.html', '::part() forwarding through exportparts and its invalidation (row 122)'),
    ('css/css-shadow/part/both-part-and-exportparts.html', '::part() forwarding through exportparts and its invalidation (row 122)'),
    ('css/css-shadow/part/precedence-part-vs-part.html', '::part() forwarding through exportparts and its invalidation (row 122)'),
    ('css/css-shadow/part/invalidation-change-exportparts-forward.html', '::part() forwarding through exportparts and its invalidation (row 122)'),
    ('css/css-shadow/part/invalidation-change-part-name-forward.html', '::part() forwarding through exportparts and its invalidation (row 122)'),
    ('css/css-shadow/part/invalidation-complex-selector-forward.html', '::part() forwarding through exportparts and its invalidation (row 122)'),
    ('css/css-shadow/slotted-parsing.html', 'shadow syntax and value parsing outside the parsing directory'),
    ('css/css-shapes/basic-shape-circle-ellipse-serialization.html', 'shapes value or rule serialization; no rendered boxes'),
    ('css/css-shapes/shape-functions/circle-function-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-functions/ellipse-function-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-functions/inset-function-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-functions/path-function-computed-collision.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-functions/path-function-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-functions/polygon-function-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-functions/polygon-function-round-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-functions/rect-function-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-functions/shape-function-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-functions/xywh-function-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-outside/values/shape-outside-computed-shape-000.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-outside/values/shape-outside-computed-shape-001.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-shapes/shape-outside/values/shape-outside-gradient-computed.html', 'shapes computed style and inheritance; no rendered box assertions'),
    ('css/css-sizing/stretch/parsing.html', 'sizing syntax and value parsing outside the parsing directory'),
    ('css/css-tables/table-cell-writing-mode-computed.html', 'tables computed style and inheritance; no rendered box assertions'),
    ('css/css-tables/table-position-sticky-computed.html', 'tables computed style and inheritance; no rendered box assertions'),
    ('css/css-text/tab-size/tab-size-computed-value-001.html', 'text computed style and inheritance; no rendered box assertions'),
    ('css/css-text/word-spacing/word-spacing-computed-001.html', 'text computed style and inheritance; no rendered box assertions'),
    ('css/css-text-decor/text-decoration-thickness-computed.html', 'text decor computed style and inheritance; no rendered box assertions'),
    ('css/css-text-decor/text-underline-offset-computed.html', 'text decor computed style and inheritance; no rendered box assertions'),
    ('css/css-transforms/animation/transform-interpolation-computed-value.html', 'transforms computed style and inheritance; no rendered box assertions'),
    ('css/css-transforms/transform-and-individual-transform-properties-computed-style.html', 'transforms computed style and inheritance; no rendered box assertions'),
    ('css/css-typed-om/parse-calc-expressions.html', 'typed om syntax and value parsing outside the parsing directory'),
    ('css/css-typed-om/stylevalue-objects/parse-invalid.html', 'typed om syntax and value parsing outside the parsing directory'),
    ('css/css-typed-om/stylevalue-objects/parse.html', 'typed om syntax and value parsing outside the parsing directory'),
    ('css/css-typed-om/stylevalue-objects/parseAll-invalid.html', 'typed om syntax and value parsing outside the parsing directory'),
    ('css/css-typed-om/stylevalue-objects/parseAll.html', 'typed om syntax and value parsing outside the parsing directory'),
    ('css/css-typed-om/stylevalue-serialization/cssImageValue.html', 'typed om value or rule serialization; no rendered boxes'),
    ('css/css-typed-om/stylevalue-serialization/cssStyleValue-cssom.html', 'typed om value or rule serialization; no rendered boxes'),
    ('css/css-typed-om/stylevalue-serialization/cssStyleValue-string.html', 'typed om value or rule serialization; no rendered boxes'),
    ('css/css-typed-om/stylevalue-serialization/cssUnparsedValue.html', 'typed om value or rule serialization; no rendered boxes'),
    ('css/css-typed-om/stylevalue-subclasses/cssUnparsedValue-empty.any.js', 'typed om style value object and CSSOM behavior'),
    ('css/css-typed-om/stylevalue-subclasses/cssUnparsedValue-indexed-getter-setter.html', 'typed om style value object and CSSOM behavior'),
    ('css/css-typed-om/stylevalue-subclasses/cssUnparsedValue-iterable.html', 'typed om style value object and CSSOM behavior'),
    ('css/css-typed-om/stylevalue-subclasses/cssUnparsedValue-length.html', 'typed om style value object and CSSOM behavior'),
    ('css/css-typed-om/stylevalue-subclasses/cssUnparsedValue.html', 'typed om style value object and CSSOM behavior'),
    ('css/css-ui/accent-color-computed.html', 'ui computed style and inheritance; no rendered box assertions'),
    ('css/css-ui/accent-color-parsing.html', 'ui syntax and value parsing outside the parsing directory'),
    ('css/css-ui/animation/caret-animation-parsing.html', 'ui syntax and value parsing outside the parsing directory'),
    ('css/css-ui/appearance-parsing.html', 'ui syntax and value parsing outside the parsing directory'),
    ('css/css-ui/appearance-serialization.html', 'ui value or rule serialization; no rendered boxes'),
    ('css/css-ui/caret-shape-parsing.html', 'ui syntax and value parsing outside the parsing directory'),
    ('css/css-ui/webkit-appearance-parsing.html', 'ui syntax and value parsing outside the parsing directory'),
    ('css/css-ui/webkit-appearance-serialization.html', 'ui value or rule serialization; no rendered boxes'),
    ('css/css-values/attr-parse-url.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-values/attr-serialization.html', 'values value or rule serialization; no rendered boxes'),
    ('css/css-values/calc-dimension-serialization-order.html', 'values value or rule serialization; no rendered boxes'),
    ('css/css-values/calc-invalid-parsing.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-values/calc-serialization-002.html', 'values value or rule serialization; no rendered boxes'),
    ('css/css-values/calc-serialization.html', 'values value or rule serialization; no rendered boxes'),
    ('css/css-values/calc-size/calc-size-parsing.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-values/calc-size/interpolate-size-parsing.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-values/ident-function-parsing.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-values/inherit-function-parsing.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-values/tree-counting/calc-sibling-function-parsing.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-values/urls/url-request-modifiers-font-face-parsing.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-values/urls/url-request-modifiers-import-parsing.sub.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-values/viewport-units-parsing.html', 'values syntax and value parsing outside the parsing directory'),
    ('css/css-view-transitions/computed-style-no-active-transition.html', 'view transitions computed style and inheritance; no rendered box assertions'),
    ('css/css-view-transitions/navigation/with-types/at-rule-with-types-parsing.html', 'view transitions syntax and value parsing outside the parsing directory'),
    ('css/css-view-transitions/pseudo-computed-style-stays-in-sync-with-new-element.html', 'view transitions computed style and inheritance; no rendered box assertions'),
    ('css/css-view-transitions/pseudo-get-computed-style-clean-style.html', 'view transitions computed style and inheritance; no rendered box assertions'),
    ('css/css-view-transitions/pseudo-get-computed-style-escaped-star.html', 'view transitions computed style and inheritance; no rendered box assertions'),
    ('css/css-view-transitions/pseudo-get-computed-style.html', 'view transitions computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/computedStyle-zoom.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/zoom/computed-border-width-keywords.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/zoom/computed-column-rule-width-keywords.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/zoom/computed-initial.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/zoom/computed-outline-width-keywords.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/zoom/line-height-computed.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/zoom/matrix-zoom-anim-computed.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/zoom/svg-computed-style.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/zoom/text-indent-computed.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-viewport/zoom/translate-zoom-anim-computed.html', 'transform animation with percentage translations of the box; viewport zoom'),
    ('css/css-viewport/zoom/translate-matrix-zoom-anim-accumulated-computed.html', 'transform animation accumulation with mixed percentage-translation geometry'),
    ('css/css-viewport/zoom/word-spacing-inherited-computed.html', 'viewport computed style and inheritance; no rendered box assertions'),
    ('css/css-writing-modes/forms/button-appearance-native-computed-style.html', 'the logical and the physical size of a control in each writing mode'),
    ('css/css-writing-modes/forms/color-input-appearance-native-computed-style.html', 'the logical and the physical size of a control in each writing mode'),
    ('css/css-writing-modes/forms/date-input-appearance-native-computed-style.html', 'the logical and the physical size of a control in each writing mode'),
    ('css/css-writing-modes/forms/file-input-computed-style.html', 'the logical and the physical size of a control in each writing mode'),
    ('css/css-writing-modes/forms/meter-appearance-native-computed-style.optional.html', 'the logical and the physical size of a control in each writing mode'),
    ('css/css-writing-modes/forms/progress-appearance-native-computed-style.optional.html', 'the logical and the physical size of a control in each writing mode'),
    ('css/css-writing-modes/forms/select-appearance-native-computed-style.html', 'the logical and the physical size of a control in each writing mode'),
    ('css/css-writing-modes/text-combine-upright-parsing-digits-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/text-combine-upright-parsing-digits-002.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/text-combine-upright-parsing-invalid-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/text-combine-upright-parsing-invalid-002.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/text-combine-upright-parsing-valid-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/text-orientation-parsing-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/text-orientation-parsing-sideways-right-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/unicode-bidi-parsing-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/unicode-bidi-parsing-002.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/wm-propagation-body-computed-direction-001.html', 'writing modes computed style and inheritance; no rendered box assertions'),
    ('css/css-writing-modes/wm-propagation-body-computed-direction-002.html', 'writing modes computed style and inheritance; no rendered box assertions'),
    ('css/css-writing-modes/wm-propagation-body-computed-root.html', 'writing modes computed style and inheritance; no rendered box assertions'),
    ('css/css-writing-modes/wm-propagation-body-computed-writing-mode.html', 'writing modes computed style and inheritance; no rendered box assertions'),
    ('css/css-writing-modes/writing-mode-parsing-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/writing-mode-parsing-sideways-lr-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/writing-mode-parsing-sideways-rl-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/css-writing-modes/writing-mode-parsing-svg1-001.html', 'writing modes syntax and value parsing outside the parsing directory'),
    ('css/fill-stroke/webkit-text-stroke-computed.html', 'fill stroke computed style and inheritance; no rendered box assertions'),
    # Geometry Interfaces Module Level 1 (lane smalls4, queue 117, main's ruling smalls4-1, 2026-12-01):
    # DOMPoint, DOMRect, DOMQuad and DOMMatrix value objects, their arithmetic, parsing and
    # serialization. A ratified-track CSS WG spec all three browsers ship (DOMMatrix, DOMPoint,
    # DOMQuad, DOMRect, WebKitCSSMatrix), not tentative, no layout: the files compute on numbers.
    # DOMRectList.html reads getClientRects() of a laid-out element and expects one box: in since the
    # layout answers it (December 2026).
    ('css/geometry/', 'Geometry Interfaces 1: DOMPoint, DOMRect, DOMQuad and DOMMatrix value objects, their arithmetic, parsing and serialization; no layout'),
    ('css/mediaqueries/aspect-ratio-serialization.html', 'mediaqueries value or rule serialization; no rendered boxes'),
    ('css/mediaqueries/at-custom-media-parsing.html', 'mediaqueries syntax and value parsing outside the parsing directory'),
    ('css/mediaqueries/match-media-parsing.html', 'mediaqueries syntax and value parsing outside the parsing directory'),
    ('css/mediaqueries/mq-escaped-serialization.html', 'mediaqueries value or rule serialization; no rendered boxes'),
    # Lane icon2 (main's ruling icon2-1, 2026-11-29): Media Queries 5's user-preference and
    # display features, matchMedia only, no geometry. Shipped (wpt.fyi stable 2026-11-28, Chrome /
    # Firefox / Safari): prefers-color-scheme 18/18/18, prefers-contrast 26/26/26,
    # prefers-reduced-motion 16/16/16, forced-colors 16/16/16, dynamic-range 18/21/18 of 23,
    # prefers-reduced-transparency (Chrome alone ships it) 17/13/13 of 17, inverted-colors (Safari
    # alone) 11/11/15 of 15. Not prefers-reduced-data.html: no browser ships it (13/17 in all three),
    # so it stays out by the scope line (the user's ruling icon2-7, 2026-11-29); the feature itself is
    # implemented by the user's ruling icon2-5 and pinned by src/css/media_queries.zig's tests.
    ('css/mediaqueries/prefers-color-scheme.html', 'MQ5 12.5 prefers-color-scheme through matchMedia (lane icon2)'),
    ('css/mediaqueries/prefers-contrast.html', 'MQ5 12.3 prefers-contrast through matchMedia (lane icon2)'),
    ('css/mediaqueries/prefers-reduced-motion.html', 'MQ5 12.1 prefers-reduced-motion through matchMedia (lane icon2)'),
    ('css/mediaqueries/prefers-reduced-transparency.html', 'MQ5 12.2 prefers-reduced-transparency through matchMedia; Chrome ships it (lane icon2)'),
    ('css/mediaqueries/forced-colors.html', 'MQ5 12.4 forced-colors through matchMedia (lane icon2)'),
    ('css/mediaqueries/inverted-colors.html', 'MQ5 6.6 inverted-colors through matchMedia; Safari ships it (lane icon2)'),
    ('css/mediaqueries/dynamic-range.html', 'MQ5 6.5 dynamic-range through matchMedia (lane icon2)'),

    # --- Editing and syntax quirks, without caret/box geometry. ------------
    ('editing/',              'editing commands, DOM mutations and input events'),
    # GitHub #1342: what the user puts in, as React hears it. The rest of uievents/ presses keys and a mouse at places of a page.
    ('uievents/textInput/',   'the textInput event, before the text that the user puts in'),
    ('quirks/',               'quirks mode: class names, colors and lengths, and how high lines, cells and what has a height in percent are (#1434, #512, #1746)'),

    # --- Scripting and the event loop. -------------------------------------
    ('html/webappapis/timers/',                   'setTimeout/setInterval and their clamping'),
    ('html/webappapis/microtask-queuing/',        'queueMicrotask and microtask ordering'),
    ('html/webappapis/structured-clone/',         'postMessage payloads'),
    # HTML Infrastructure (surveyed and approved 2026-11-26 4:14 AM ET, lane sab1):
    # 69 testharness files in MANIFEST (1 reftest excluded by testharness-only rule;
    # 5 query-encoding geometry+decoder files and 3 WebCodecs/MSE transfer files excluded
    # below; the 1 .xhtml file is in since 2026-12-24).
    ('html/infrastructure/',
     'HTML infrastructure: common DOM collections, structured clone / SharedArrayBuffer, URL resolution and base URLs (decoder/WebCodecs/MSE exclusions below)'),
    ('html/webappapis/scripting/',                'onX handlers, error reporting'),
    ('html/webappapis/atob/',                     'base64'),
    ('html/webappapis/dynamic-markup-insertion/', 'innerHTML, document.write'),

    # --- Element interfaces. -----------------------------------------------
    ('html/semantics/forms/',              'form controls: value, checkedness, validation, submission'),
    ('html/semantics/disabled-elements/disabled-checkbox-click.html', 'a press on a disabled check box, which leaves it as it is (#1721)'),
    ('html/semantics/disabled-elements/disabledElement.html', 'which elements with the attribute disabled can have the focus (#1721)'),
    ('html/semantics/scripting-1/',        '<script> loading and execution'),
    ('import-maps/',                       'import maps: what a module\'s name stands for, by folders, scopes, several maps and with integrity'),
    ('html/semantics/document-metadata/',  'title, link, style, meta, base'),
    ('html/semantics/selectors/',          'querySelector / matches'),
    ('html/semantics/tabular-data/',       'table element parsing quirks'),
    ('html/semantics/the-button-element/', 'button'),
    ('html/semantics/links/',              'a, href'),
    ('html/semantics/embedded-content/the-iframe-element/', 'iframe, full spec minus rendering'),
    ('html/semantics/embedded-content/the-img-element/current-pixel-density/error.html', 'the size of a picture that did not load, whatever the density of its source (#1505)'),
    # Lane cmds1 (GitHub #707; the integrator's ruling, 2026-12-25): a hyperlink's downloads and a frame's, which Crane has since then.
    # The six of a sandboxed frame are tentative by name alone: the flag is HTML's ("sandboxed downloads", 7.1.5; 7.4.5 step 5.5.2), and
    # each passes whole in one browser at least (wpt.fyi stable, the aligned runs of 2026-12-18: Chrome 159, Firefox 162, Safari 27.3).
    ('html/semantics/embedded-content/the-area-element/area-download-click.html', "an area's download"),
    ('html/semantics/embedded-content/the-iframe-element/iframe_sandbox_anchor_download_allow_downloads.tentative.html', "a sandboxed frame's downloads"),
    ('html/semantics/embedded-content/the-iframe-element/iframe_sandbox_anchor_download_block_downloads.tentative.html', "a sandboxed frame's downloads"),
    ('html/semantics/embedded-content/the-iframe-element/iframe_sandbox_navigation_download_allow_downloads.sub.tentative.html', "a sandboxed frame's downloads"),
    ('html/semantics/embedded-content/the-iframe-element/iframe_sandbox_navigation_download_block_downloads.sub.tentative.html', "a sandboxed frame's downloads"),
    ('html/semantics/embedded-content/the-iframe-element/iframe_sandbox_window_open_download_allow_downloads.tentative.html', "a sandboxed frame's downloads"),
    ('html/semantics/embedded-content/the-iframe-element/iframe_sandbox_window_open_download_block_downloads.tentative.html', "a sandboxed frame's downloads"),
    ('html/semantics/text-level-semantics/the-a-element/a-download-click', "a hyperlink's download"),
    # Media elements and text tracks (the integrator, 2026-11-23, lane vtt1's survey: 312 testharness
    # sources, 7 tentative out by the blanket rule; reftests and crashtests are not testharness). A file that
    # only waits on a video or non-WAV audio decoder is needs-decoder in tools/wpt_gate_exemptions.txt.
    ('html/semantics/embedded-content/media-elements/',
     'audio/video: resource selection, loading, the media timeline, and text tracks (TextTrack, TextTrackCue, VTTCue, <track>)'),
    # Surveyed and approved by the integrator (2026-11-25 4:46 PM ET, lane media1): 39 testharness files
    # across both directories (reftests and crashtests are not testharness); 1 needs-renderer and 5 needs-decoder in
    # exemptions. The 20 files that load lazily by the viewport joined in December 2026, with the layout.
    ('html/semantics/embedded-content/the-audio-element/',
     'audio element: Audio() constructor and eager/deferred loading'),
    ('html/semantics/embedded-content/the-video-element/',
     'video element: tabindex, empty src, dimensions, eager/deferred loading'),
    ('webvtt/api/',     'WebVTT 9: VTTCue and VTTRegion'),
    ('webvtt/parsing/', 'WebVTT 6: file parsing through <track>, cue text parsing through getCueAsHTML; webvtt/rendering/ is reftests only (geometry)'),
    # Lane ifr1 b1 (the integrator, 2026-11-14): Fullscreen is a WHATWG Living
    # Standard all three browsers ship; Crane keeps its state functional (the
    # fullscreen flag, the fullscreen element, its events, :fullscreen), nothing
    # drawn. The size of the screen and the reftests are out.
    ('fullscreen/', 'Fullscreen API: requestFullscreen/exitFullscreen, the fullscreen element and events, :fullscreen'),
    # Pointer Lock 2.0 (the integrator, 2026-12-24, with the feature, #1095): all three browsers ship it. The lock is state
    # and events, nothing drawn. The files that fewer than two browsers pass are excluded below.
    ('pointerlock/', 'Pointer Lock 2.0: the request and its conditions, the events of a mouse whose pointer is locked, the ends of a lock'),
    # Lane tpw (the integrator, 2026-11-22 12:50 AM ET, under the scope line): Page Visibility is HTML's
    # (6.2, all three browsers ship it); Screen Orientation is the W3C Screen Orientation API, whose
    # ScreenOrientation (type, angle, onchange, lock/unlock) Chrome and Firefox ship and whose reading half
    # Safari ships. Crane implements both (system visibility from the platform; lock() rejects with
    # NotSupportedError, as desktop Chrome). Manual and tentative files are out by the blanket rules; the
    # screen-orientation files that need a device able to lock the orientation are excluded below.
    ('page-visibility/', 'Page Visibility (HTML 6.2): visibilityState, hidden, visibilitychange, through minimize/restore and unload'),
    ('screen-orientation/', 'Screen Orientation API: ScreenOrientation reading, change events, lock/unlock argument and state checks; device-lock files excluded below'),
    # Lane tpw (the integrator, 2026-11-22 2:56 AM ET): Resize Observer 1 (W3C, all three browsers ship it); Crane
    # implements it (lane tpf 227027b88: the gather/broadcast steps at the rendering steps, the sizes from the layout).
    ('resize-observer/', 'Resize Observer: observe/unobserve/disconnect, the first observation, callbacks, errors, IDL; vertical writing modes and zoom are out below'),

    # --- iframe needs real browsing contexts; navigation needs the rest. ----
    ('html/browsers/windows/',           'nested browsing contexts, contentWindow'),
    ('html/browsers/the-window-object/', 'window, cross-document postMessage'),
    ('html/browsers/origin/',            'same-origin checks for iframe'),
    ('html/browsers/history/',           'session history'),
    ('html/browsers/browsing-the-web/navigating-across-documents/',
                                         'navigate to a URL and load a document'),
    ('html/browsers/browsing-the-web/history-traversal/',  'back / forward'),
    ('html/browsers/browsing-the-web/unloading-documents/', 'beforeunload, unload'),
    ('html/browsers/browsing-the-web/back-forward-cache/', 'history document preservation and restoration'),
    ('html/browsers/browsing-the-web/overlapping-navigations-and-traversals/', 'ordering and cancellation of concurrent navigations'),
    ('html/browsers/browsing-the-web/scroll-to-fragid/', 'the scroll to the fragment of a URL; the layout says where that is'),
    ('html/cross-origin-', 'cross-origin policies, isolation and navigation; COOP/COEP implementation is separately queued'),

    # --- Networking. All of it through libcurl. ----------------------------
    ('fetch/api/',     'Fetch API; already reaches LibcurlBackend'),
    ('fetch/metadata/', 'Sec-Fetch request metadata and redirect behavior'),
    ('fetch/content-encoding/zstd/', 'HTTP Zstandard content decoding'),
    ('fetch/fetch-later/', 'deferred Fetch API; merged Fetch spec, approved by the user 2026-10-22'),
    ('fetch/data-urls/', 'the data: URL processor and forgiving-base64 (Fetch); all three browsers pass every subtest (wpt.fyi stable, 2026-11-24); approved by the integrator 2026-11-24, lane core1'),
    ('xhr/',           'XMLHttpRequest; today calls simulateFetch, must route to fetch'),
    ('websockets/',    'WebSocket API; WebSocketStream remains deferred below'),
    ('cookiestore/',   "CookieStore; must unify onto curl's cookie engine"),

    # --- Already in the runner's scope and largely working. ----------------
    ('navigation-api/', 'Navigation API - in scope: a headless engine navigates'),
    ('url/', 'URL'), ('urlpattern/', 'URLPattern'), ('encoding/', 'Encoding'),
    ('console/', 'Console'), ('mimesniff/', 'MIME Sniffing'), ('streams/', 'Streams'),
    ('webidl/', 'WebIDL'),
    # Lane tpw (the integrator, 2026-11-22 10:51 AM ET, under the scope line): ECMA-402 leaves a locale's
    # formatted output implementation-defined, and this file pins what web compatibility requires of it
    # (U+0020 before AM/PM in en and en-US, yyyy-mm-dd for en-CA and sv-SE; Chromium 1414292 and 1418727,
    # Mozilla 1864612). ECMA-402 is a ratified Ecma standard, the file is not tentative and reads no
    # geometry, and all three browsers ship it (wpt.fyi aligned runs at a3830cd8f7: Chrome 158, Firefox 160,
    # Safari 27.2 4/4 each). Crane answers through V8's ICU (lane icu1): 3/4 on generation 236, 4/4 with ICU.
    ('ecmascript/locale-compat.html', 'ECMA-402 web-compat requirements on implementation-defined locale formatting (all three browsers ship them)'),
    # Lane tpw (the integrator, 2026-11-22 10:57 AM ET, the same scope line): RegExp lookbehind assertions
    # (ECMA-262 since ES2018, ratified; V8's port of test262's built-ins/RegExp/lookBehind cases), not
    # tentative, no geometry; all three browsers ship it (wpt.fyi aligned runs at a3830cd8f7: Chrome 158,
    # Firefox 160, Safari 27.2 17/17 each).
    ('ecmascript/regexp-lookbehind.html', 'ECMA-262 RegExp lookbehind assertions (ES2018; all three browsers ship them)'),

    # --- Tier 1: core headless APIs real apps and agents use (the user, 2026-10-01). ---
    ('shadow-dom/',    'DOM Standard shadow trees, slots, retargeting'),
    ('IndexedDB/',     'IndexedDB'),
    ('WebCryptoAPI/',  'Web Crypto (crypto.subtle, getRandomValues)'),
    # Lane webauthn1 (the integrator, 2026-11-28 3:24 AM ET: "worklist 54 files approved"): Web
    # Authentication Level 3 against virtual authenticators (testdriver's WebAuthn WebDriver extension
    # commands); the two .tentative files stay out by the blanket tentative exclusion.
    ('webauthn/',      'Web Authentication L3: navigator.credentials, PublicKeyCredential, virtual authenticators'),
    ('credential-management/', 'Credential Management 1: the container, a password and an account of a provider that a page made (#223)'),
    ('webstorage/',    'localStorage / sessionStorage and storage events'),
    ('domxpath/',      'document.evaluate / XPath'),
    ('domparsing/',    'DOMParser, XMLSerializer, innerHTML/outerHTML, insertAdjacentHTML'),
    ('selection/',     'Selection API'),
    ('cookies/',       'HTTP cookie semantics through libcurl'),
    # Clear Site Data (#1169): every file of it but the reload of browsing contexts, which no browser passes (below), and
    # the two tentative ones about the partitions of a cache.
    ('clear-site-data/', 'the Clear-Site-Data header: cookies, storages, the HTTP cache'),
    ('wasm/core/',     'WebAssembly core conformance'),
    ('wasm/jsapi/',    'WebAssembly JavaScript API'),
    ('wasm/webapi/',   'WebAssembly Web API integration'),
    ('wasm/serialization/', 'WebAssembly module serialization'),
    ('wasm/create_multiple_memory.worker.js', 'WebAssembly memory creation in workers'),
    # Wide arithmetic is the explicit approved tentative entry above.
    # Other WebAssembly proposals remain outside these core/API prefixes.
    ('FileAPI/',       'Blob, File, FileReader, blob URLs'),
    ('workers/',       'dedicated and shared workers'),

    # --- Tier 2: security, performance timing, service workers (the user, 2026-10-01). ---
    ('referrer-policy/',           'Referrer Policy'),
    ('content-security-policy/',   'Content Security Policy'),
    # HTML 7.7 X-Frame-Options (the integrator, 2026-11-25 7:41 PM ET, lane xfo1):
    # all 6 files are testharness, 0 geometry, merged HTML spec, shipped by all
    # three browsers (wpt.fyi c197984917: Chrome 160 / Firefox 163 / Safari 257).
    ('x-frame-options/',           'X-Frame-Options framing control (HTML 7.7)'),
    ('mixed-content/',             'Mixed Content'),
    ('cors/',                      'CORS'),
    ('subresource-integrity/',     'Subresource Integrity'),
    ('trusted-types/',             'Trusted Types'),
    ('sanitizer-api/',             'HTML Sanitizer API'),
    ('upgrade-insecure-requests/', 'Upgrade Insecure Requests'),
    ('service-workers/',           'Service Workers and the Cache API'),
    ('user-timing/',               'User Timing'),
    ('resource-timing/',           'Resource Timing'),
    ('navigation-timing/',         'Navigation Timing'),
    ('performance-timeline/',      'Performance Timeline'),
    # Lane loaf1 (the integrator's approval, 11:12 AM ET 2026-11-28): Long
    # Animation Frames, which Chrome ships (wpt.fyi stable 2026-11-28 at WPT
    # 67903cd58b: Chrome 158 129/158; Firefox 161 and Safari 27.2 ship none -
    # mozilla/standards-positions#929 positive, bug 1348405 in progress). The
    # 13 tentative files stay out by the blanket rule: the conditional-*
    # (Edge's Conditional Tracing explainer), congested-moment-worker,
    # script-count, performance-bind, stream-source-location and
    # promise-import (spec PR #46 open) - none in the Editor's Draft.
    ('long-animation-frame/',      'Long Animation Frames'),
    # Lane evt657 (GitHub #58; the integrator's approval, 2:55 AM ET 2026-12-24): the page's own scheduler, Prioritized Task
    # Scheduling (Chrome since 94, scheduler.yield() since 129; Firefox since 142; Safari has it behind a preference, its members
    # rejecting). The tentative files - TaskSignal.any() and scheduler/tentative/, yield()'s among them - stay out by the blanket
    # rule.
    ('scheduler/',                 'Prioritized Task Scheduling'),
    # And the tasks that took too long (Long Tasks; Chrome alone, since 58): a page that yields asks for these to see what it has
    # to split, and what that did.
    ('longtask-timing/',           'Long Tasks'),
    # Lane bindfix2 batch 2 ([ruling bindfix2-3], the integrator's approval,
    # 2026-11-29): Event Timing's counts and interactions, which all three
    # ship (wpt.fyi stable 2026-11-28 at WPT 67903cd58b: event-counts-zero,
    # event-click-counts, event-counts-maplike-validate-iterators and
    # interaction-count-click/-press-key/-tap 1/1 in Chrome 158, Firefox 161
    # and Safari 27.2; idlharness.window 33/34 in each). Only these files: the
    # rest of event-timing/ asserts durations measured to the next paint and
    # pointer geometry, which wait for a renderer.
    ('event-timing/event-counts-', 'Event Timing: performance.eventCounts'),
    ('event-timing/event-click-counts.html', 'Event Timing: eventCounts after clicks'),
    ('event-timing/interaction-count-', 'Event Timing: performance.interactionCount'),
    ('event-timing/idlharness', 'Event Timing: interface shape conformance'),
    ('hr-time/',                   'High Resolution Time'),
    ('beacon/',                    'Beacon'),
    ('eventsource/',               'Server-Sent Events'),
    ('webmessaging/',              'MessageChannel, BroadcastChannel, postMessage'),
    ('web-locks/',                 'Web Locks'),
    ('compression/',               'Compression Streams'),
    ('permissions/',               'Permissions API'),
    # In since December 2026 (GitHub #2183).
    ('gpc/',                       'Global Privacy Control: navigator.globalPrivacyControl and Sec-GPC'),
    # In since December 2026 (GitHub #1565, #1618).
    ('storage/',                   'the Storage standard: navigator.storage'),
    # Lane clip1 (GitHub #125, [ruling clip1-1], the integrator 2026-12-05): the
    # Clipboard API and events - navigator.clipboard, Clipboard, ClipboardItem
    # and the copy/cut/paste events. A W3C Working Draft all three browsers ship
    # (wpt.fyi stable runs at 76f161bdd1, 2026-12-04: Chrome 158 237/253,
    # Firefox 161 201/253, Safari 27.2 184/246 subtests over clipboard-apis/).
    # Its .tentative. files stay out by the blanket rule; the -manual files are
    # not testharness.
    ('clipboard-apis/',            'Async Clipboard API, ClipboardItem and clipboard events'),
    # Lane geo1 (2026-11-26): W3C Geolocation API (CR 26 March 2026) + §12
    # emulation + CDP Emulation.setGeolocationOverride. All 24 testharness files
    # pass with 0 blockers: Crane 130/134 subtests (generation 240,
    # sweep-8701bfc69) against Chrome 157 127/134, Firefox 160 107/134 and
    # Safari 27.2 94/133 on wpt.fyi's aligned stable runs at 2358bd4835
    # (2026-11-13; runs 4786307730243584, 4877168468033536, 6479119966273536;
    # legacy_status over these 24 files, re-read by lane smalls3 2026-12-01).
    # Crane fails 4: the two accuracyMode "approximate" subtests (getCurrent-
    # and watchPosition-accuracyMode) - accuracyMode is in no merged spec
    # (w3c/geolocation PR #195 closed unmerged, PR #233 open; absent from the
    # 2026-11-18 Editor's Draft) and no browser passes them on wpt.fyi, whose
    # runs are desktop builds - and two subtests of non-fully-active.https.html
    # whose error path ends in assert_false(result.success) with `success`
    # undefined. The three accuracyMode files stay (ruling smalls3-9): Chrome
    # ships accuracyMode on Android since 153 (chromestatus 5143609755828224,
    # desktop planned for 165; Chromium 85c0fa332560
    # components/content_settings/core/common/features.cc
    # kApproximateGeolocationPermission enabled by default on Android, and
    # runtime_enabled_features.json5 ApproximateGeolocationWebVisibleAPI
    # "stable" there), while Gecko and WebKit have no accuracyMode in
    # PositionOptions (Firefox's standards position: negative; WebKit's:
    # support). Same results at fe0710b861 (2026-11-30).
    ('geolocation/',               'W3C Geolocation API (CR 2026-03-26) and §12 emulation'),
    # Lane rc9 Part C survey (2026-11-26): the 6 non-geometry IntersectionObserver
    # API testharness files (35/35 PASS, 0 blockers on server1; the other 144 files
    # assert layout/scroll/box geometry and stay out until a 0.2 renderer exists).
    ('intersection-observer/observer-attributes.html', 'IntersectionObserver constructor defaults and attribute getters (no geometry)'),
    ('intersection-observer/observer-exceptions.html', 'IntersectionObserver constructor and observe() validation (no geometry)'),
    ('intersection-observer/observer-callback-arguments.html', 'IntersectionObserver callback this and arguments (no geometry)'),
    ('intersection-observer/callback-cross-realm-report-exception.html', 'IntersectionObserver cross-realm exception reporting (no geometry)'),
    ('intersection-observer/thresholds-frozen-array.html', 'IntersectionObserver.thresholds FrozenArray (no geometry)'),
    ('intersection-observer/root-is-table-with-overflow-scroll.html', 'an IntersectionObserver whose root is a table (#512)'),
    ('intersection-observer/root-margin-scroll-margin-units.html', 'IntersectionObserver rootMargin/scrollMargin unit serialization (no geometry)'),
    # Lane smalls2 io2 (2026-11-28, main's approval 12:10 AM ET 11-29): run the
    # update intersection observations steps 5-6 (another document; outside the
    # root's containing block chain, read from computed style) are geometry-free
    # since smalls2; all three browsers ship IntersectionObserver. Tip 10/10
    # STABLE, base 0/10 (server1, repeat series, pair smalls2-io).
    ('intersection-observer/explicit-root-different-document.html', 'IntersectionObserver step 5: a target in another document is not intersecting (no geometry since smalls2)'),
    ('intersection-observer/not-in-containing-block-chain.html', 'IntersectionObserver step 6: a target outside the root\'s containing block chain is not intersecting (no geometry since smalls2)'),
    # Codex row 131's candidates (2026-11-01): files its CSS property-family work
    # changed outside the parsing directories, screened against the scope line
    # (merged or ratified spec, shipped by at least one browser, not tentative, no
    # geometry). 58 of its 68 qualify; the other ten read laid-out sizes or are
    # tentative. Measured per file in tmp/analysis/archive/codex-cssfam-row131/.
    ('css/css-break/animation/break-no-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-break/animation/orphans-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-break/animation/widows-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-break/page-break-important.html', 'property syntax, cascade or computed value outside the parsing directory'),
    ('css/css-break/page-break-legacy-shorthands.html', 'property syntax, cascade or computed value outside the parsing directory'),
    ('css/css-font-loading/empty-family-load.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/font-face-reject.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontface-css-connected-descriptors.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontface-font-variation-settings-persisted-js-api.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontface-fonts-loading.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontface-invalid-arraybuffer.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontface-loadingevent.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontface-override-descriptor-getter-setter.sub.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontface-width.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontfaceset-clear-css-connected.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontfaceset-delete-css-connected.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontfaceset-has.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontfaceset-load-css-connected.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontfaceset-load-css-wide-keywords.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontfaceset-load-var.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontfaceset-update-after-stylesheet-change.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/fontfacesetloadevent-constructor.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/historical.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/idlharness.https.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-font-loading/nonexistent-file-url.html', 'CSS Font Loading API: FontFace and FontFaceSet'),
    ('css/css-fonts/animations/font-palette-animation-not-specified-endpoints.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-fonts/animations/font-palette-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-fonts/animations/multiple-elements-font-palette-animation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-fonts/font-palette-vs-shorthand.html', 'property syntax, cascade or computed value outside the parsing directory'),
    ('css/css-images/animation/object-view-box-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-lists/animations/list-style-image-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-lists/counter-important.html', 'property syntax, cascade or computed value outside the parsing directory'),
    ('css/css-lists/list-style-type-transition-tree-scope-custom-ident.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-lists/list-style-type-transition-tree-scope-keyword.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/css-lists/nested-list-with-list-style-type-none.html', 'property syntax, cascade or computed value outside the parsing directory'),
    ('css/css-tables/animations/border-spacing-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-anchor-composition.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-anchor-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-distance-composition.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-distance-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-composition.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-coord-box-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-interpolation-001.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-interpolation-002.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-interpolation-003.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-interpolation-004.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-interpolation-005.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-interpolation-006.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-interpolation-007.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-interpolation-008.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-path-interpolation-009.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-position-composition.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-position-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-rotate-composition.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-rotate-interpolation-math-functions.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/animation/offset-rotate-interpolation.html', 'computed values sampled from animations and transitions (no geometry)'),
    ('css/motion/offset-supports-calc.html', 'property syntax, cascade or computed value outside the parsing directory'),

    # HTML 13.2.8 "Speculative HTML parsing" (lane pscan1, 2026-11-21; main's GO 5:46 AM ET, ASK A): the
    # speculative parser a waiting HTML parser runs, a section of the HTML Standard all three browsers ship
    # (aligned stable runs at 2358bd4835: of these 126 files 89 pass in Chrome 157, Firefox 160 and Safari
    # 27.2, 30 in two of them). The generated files keep their .tentative names because the section leaves
    # the mechanism open; each is listed here, exactly, to waive only the tentative exclusion below.
    ('html/syntax/speculative-parsing/generated/document-write/base-href-script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/base-in-dsd.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/base-nonexistent.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/image-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/img-data-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/img-src-crossorigin.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/img-src-loading-lazy.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/img-src-referrerpolicy-no-referrer.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/img-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/img-srcset.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-no-rel.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-alternate-stylesheet.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-preload-as-font-crossorigin.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-preload-as-image.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-preload-as-script.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-preload-as-style.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-stylesheet-crossorigin.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-stylesheet-disabled.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-stylesheet-integrity.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-stylesheet-nomatch-media.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-stylesheet-referrerpolicy-no-referrer.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-stylesheet-type-text-css.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-stylesheet-unsupported-type.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/link-rel-stylesheet.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/math-font-face-script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/math-font-script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/math-script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/meta-charset-script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/meta-csp-img-src-asterisk.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/meta-csp-img-src-in-dsd.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/meta-csp-img-src-none.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/meta-referrer-no-referrer-img-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/meta-viewport-link-stylesheet-media.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/nested-template-shadowrootmode-1.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/nested-template-shadowrootmode-2.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/picture-source-br-img.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/picture-source-no-img.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/picture-source-nomatch-media.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/picture-source-unsupported-type.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src-async.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src-crossorigin.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src-defer.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src-integrity.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src-module.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src-nomodule.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src-referrerpolicy-no-referrer.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src-type-application-ecmascript.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src-unsupported-type.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/svg-image-href.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/svg-image-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/svg-image-xlinkhref.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/svg-script-href.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/svg-script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/svg-script-xlinkhref.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/template-img-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/template-link-stylesheet.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/template-script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/template-shadowrootmode-img-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/template-shadowrootmode-link-stylesheet.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/template-shadowrootmode-script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/video-poster.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/document-write/xmp-script-src.tentative.sub.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/base-href-script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/base-in-dsd.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/base-nonexistent.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/image-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/img-data-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/img-src-crossorigin.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/img-src-loading-lazy.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/img-src-referrerpolicy-no-referrer.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/img-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/img-srcset.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-no-rel.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-alternate-stylesheet.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-preload-as-font-crossorigin.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-preload-as-image.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-preload-as-script.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-preload-as-style.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-stylesheet-crossorigin.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-stylesheet-disabled.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-stylesheet-integrity.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-stylesheet-nomatch-media.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-stylesheet-referrerpolicy-no-referrer.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-stylesheet-type-text-css.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-stylesheet-unsupported-type.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/link-rel-stylesheet.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/math-font-face-script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/math-font-script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/math-script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/meta-charset-script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/meta-csp-img-src-asterisk.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/meta-csp-img-src-in-dsd.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/meta-csp-img-src-none.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/meta-referrer-no-referrer-img-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/meta-viewport-link-stylesheet-media.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/nested-template-shadowrootmode-1.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/nested-template-shadowrootmode-2.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/picture-source-br-img.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/picture-source-no-img.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/picture-source-nomatch-media.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/picture-source-unsupported-type.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src-async.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src-crossorigin.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src-defer.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src-integrity.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src-module.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src-nomodule.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src-referrerpolicy-no-referrer.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src-type-application-ecmascript.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src-unsupported-type.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/svg-image-href.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/svg-image-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/svg-image-xlinkhref.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/svg-script-href.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/svg-script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/svg-script-xlinkhref.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/template-img-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/template-link-stylesheet.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/template-script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/template-shadowrootmode-img-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/template-shadowrootmode-link-stylesheet.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/template-shadowrootmode-script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/video-poster.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
    ('html/syntax/speculative-parsing/generated/page-load/xmp-script-src.tentative.html', 'HTML 13.2.8 speculative HTML parsing (shipped by all three browsers)'),
]

# Substring or prefix -> why it is out. Only the two tentative rules below
# allow an exact-path INCLUDE exception; every other exclusion wins.
EXCLUDE = [
    # navigator.storage (#1565) is in without the buckets that a page makes beside the default one.
    ('storage/buckets/', 'navigator.storageBuckets: only Chrome has it'),
    # Credential Management 1 (#223, [ruling parse2-120]): the files that pass whole are in.
    ('credential-management/otpcredential-', 'the code of a text message (WebOTP): only Chrome has it, and the files bring a telephone for Chrome alone'),
    ('credential-management/credentialscontainer-create-basics.https.html',
     'no browser passes it whole: 16 of 17 in Chrome and in Crane; the last wants the reason of an abort() that comes after the promise is rejected'),
    ('credential-management/credentialscontainer-get-basics.https.html',
     'no browser passes it whole: 1 of 7 in Chrome, 3 of 6 in Firefox, 4 of 6 in Safari and in Crane; two want a rejection that no specification has'),
    # Lane evt657 (GitHub #58; [ruling evt657-67], 2026-12-24): two files of longtask-timing/ that no browser passes at this pin.
    ('longtask-timing/idlharness.window.js', 'fetches /interfaces/longtasks.idl, which upstream took out of interfaces/ before the pin of 2026-11-14'),
    ('longtask-timing/longtask-in-childiframe-crossorigin.html', "asks for an empty container of a frame of another origin, where Long Tasks 4.1 step 6.4.6 gives the frame's own (Chrome 159 times out on it)"),
    # DOMMatrix2DInit-validate-fixup.html: every subtest drives CanvasRenderingContext2D (setTransform and
    # addPath with a DOMMatrix2DInit) and canvas is 0.2 (the user's 2026-11-21 ruling, canvas pixels and
    # layout in 0.2; main's ruling smalls4-2). The DOMMatrix2DInit validate-and-fixup itself is pinned
    # through DOMMatrix by DOMMatrixInit-validate-fixup.html, which stays in.
    ('css/geometry/DOMMatrix2DInit-validate-fixup.html', 'every subtest calls CanvasRenderingContext2D setTransform/addPath: canvas is 0.2'),
    # Permissions-Policy clipboard-read / clipboard-write: Chrome alone gates the
    # Clipboard API on them (clipboard_promise.cc ValidatePreconditions), every
    # file here is tentative - six spell it "-tentative." and escape the blanket
    # pattern below - and the feature waits for queue 230 ([ruling clip1-1]).
    ('clipboard-apis/permissions-policy/', 'tentative Permissions-Policy clipboard features (Chrome only); queue 230'),
    # Group a remains deferred. Exact-path INCLUDE entries above record the
    # user's approved exceptions; they bypass only these tentative patterns.
    ('/tentative/', 'tentative features await individual scope approval'),
    ('.tentative.', 'tentative features await individual scope approval'),
    # Group e decisions, 2026-10-22: drafts/unmerged proposals are not yet in
    # the 0.1 worklist, even when one browser ships them.
    ('dom/observable/', 'WICG draft; deferred by the user 2026-10-22'),
    ('html/anonymous-iframe/', 'WICG draft; deferred by the user 2026-10-22'),
    ('html/document-isolation-policy/', 'WICG draft; deferred by the user 2026-10-22'),
    ('fetch/orb/', 'unmerged Fetch proposal; deferred by the user 2026-10-22'),
    # The integrator's ruling (2026-11-12 08:45 UTC, lane nav2 b10's finding) under the same line: HTML's
    # speculation rules section calls prerender rules "not-yet-accepted extensions" from WICG's
    # Prerendering Revamped (a UA may treat "prerender" as "prefetch"). Only Chrome ships them
    # (wpt.fyi stable 24ddf405a0: Chrome 157 passes, Firefox 160 ERROR "speculationrules must be
    # supported", Safari 27.2 TIMEOUT). The other pagereveal/ files stay. Revisit when prerendering
    # is merged into HTML.
    ('html/browsers/browsing-the-web/history-traversal/pagereveal/order-in-prerender-activation.https.html',
     'pagereveal at prerender activation: speculation-rules prerendering is a WICG draft only Chrome ships'),
    # The integrator's ruling (2026-11-12 10:30 UTC, lane sw2 b1's finding) under the same line: the file
    # freezes a frame with test_driver.freeze() and asserts Client.lifecycleState ("frozen"/"active"), both
    # from WICG Page Lifecycle (specs/idl/page-lifecycle.idl's partial interface Client), a Community Group
    # draft no browser ships (Chromium keeps lifecycleState behind a runtime flag). wpt.fyi stable
    # 24ddf405a0: Chrome 157, Firefox 160 and Safari 27.2 all TIMEOUT at "Test Clients.matchAll()", as
    # Crane does. Revisit when Page Lifecycle is ratified or ships.
    ('service-workers/service-worker/clients-matchall-frozen.https.html',
     'Client.lifecycleState + test_driver.freeze: WICG Page Lifecycle, shipped by no browser'),
    # The integrator's ruling (2026-11-12 10:43 UTC, lane sw2 b1's finding) under the same line (WICG drafts
    # wait even when Chrome ships them): navigator.storageBuckets is WICG Storage Buckets, a Community Group
    # draft (mozilla/standards-positions#475 positive, WebKit/standards-positions#181 open). wpt.fyi stable
    # 24ddf405a0: Chrome 157 passes (shipped since 122), Firefox 160 and Safari 27.2 0/2. Both worklist files
    # that read navigator.storageBuckets leave; Storage Buckets is a feature-queue item after 0.1.
    ('IndexedDB/storage-buckets.https.any.js', 'navigator.storageBuckets: WICG Storage Buckets, only Chrome ships'),
    ('service-workers/cache-storage/cache-storage-buckets.https.any.js',
     'navigator.storageBuckets: WICG Storage Buckets, only Chrome ships'),
    ('websockets/stream/', 'unmerged WebSocketStream proposal; deferred by the user 2026-10-22'),

    # Anything that needs layout or paint. Crane is the web platform; the host
    # supplies pixels.
    ('/canvas/',                                'graphics'),

    # 2026-10-21 proposal: exclude measured boxes and coordinate hit-testing,
    # not style reads used only to flush. Mixed files retain their functional
    # subtests; the proposal evidence names their layout-only subtests.
    # The accname alt_counter files are in since 2026-11-24 (lane a11y1, the integrator): Crane's result
    # equals Firefox 160's and Safari 27.2's subtest by subtest (follows-majority in
    # tools/wpt_gate_exemptions.txt); only Chrome names an alt counter.
    # css/css-properties-values-api/animation/ is back in (2026-11-01): it was out
    # from 2026-10-25 only until an animation engine was planned, and the user
    # put web-animations/ in 0.1 on 2026-10-29. Its files animate registered
    # custom properties with element.animate() and read getComputedStyle - no
    # geometry. Its tentative files stay out by the blanket rule.
    ('css/cssom/caretRangeFromPoint', 'asserts caret ranges from hit-tested viewport coordinates'),
    ('css/cssom/getComputedStyle-insets-relpos-inline.html', 'asserts inset pixels resolved against inline containing-block width'),
    ('fetch/metadata/generated/element-img-environment-change.', 'every case waits for srcset selection after changing the laid-out iframe viewport width'),
    ('css/css-grid/parsing/grid-template-columns-intrinsic-auto-repeat-computed.tentative.html', 'all resolved track sizes require intrinsic grid-lanes layout'),
    ('css/css-grid/parsing/grid-template-columns-intrinsic-auto-repeat-computed-withcontent.tentative.html', 'all resolved track counts/sizes require intrinsic grid-lanes layout'),
    ('css/css-grid/parsing/grid-template-columns-intrinsic-auto-repeat-computed-implicit-track.tentative.html', 'all resolved track lists assert a leading implicit track sized from grid item width'),
    ('css/css-grid/parsing/grid-template-rows-intrinsic-auto-repeat-computed.tentative.html', 'all resolved track sizes require intrinsic grid-lanes layout'),
    ('css/css-grid/parsing/grid-template-rows-intrinsic-auto-repeat-computed-withcontent.tentative.html', 'all resolved track counts/sizes require intrinsic grid-lanes layout'),
    ('css/css-grid/parsing/grid-template-rows-intrinsic-auto-repeat-computed-implicit-track.tentative.html', 'all resolved track lists assert a leading implicit track sized from grid item height'),
    # Computed-looking files reviewed with group (f), but asserting boxes.
    ('css/css-pseudo/marker-computed-size.html', 'asserts resolved marker width/height from generated text and image boxes'),
    ('css/css-writing-modes/forms/checkbox-switch-input-computed-style.tentative.html', 'asserts nonzero native widget used block/inline sizes and physical dimensions'),

    ('mathml/relations/html5-tree/canvas-visited-privacy.html', 'asserts rendered canvas getImageData pixels'),
    ('mathml/relations/html5-tree/dynamic-childlist-', 'asserts MathML layout feature detection and getBoundingClientRect sizes'),
    # The integrator's ruling (2026-11-12 08:36 UTC) under the 11-01 scope line (a file stays only when a
    # browser ships its feature): rel/relList on MathMLAnchorElement are in no spec - MathML Core's IDL (the
    # editor's draft of 2026-11-12) has href, target and HyperlinkElementUtils only - and ship in no stable
    # browser (wpt.fyi stable 24ddf405a0: Chrome 157, Firefox 160 and Safari 27.2 all 0/1); only Chromium's
    # unshipped patch has them (wpt 20a7bd3ff3, Chromium bug 510487697). Revisit when MathML Core adds them
    # or an engine ships them.
    ('mathml/relations/html5-tree/a-rel-getter-setter.html', 'rel/relList IDL on MathMLAnchorElement: in no spec, shipped by no browser'),

    # Keep non-table.html and css-table-not-focusgroup.html: they assert that
    # directional keys do not create focusgroup behavior, without box metrics.
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/col-', 'keyboard focus target depends on rendered table column geometry'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/colspan.html', 'keyboard focus target depends on spanning table-cell geometry'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/css-table.html', 'keyboard focus target depends on CSS table layout'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/does-not-wrap-or-flow.html', 'keyboard focus target depends on table row/column geometry'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/empty-spaces.html', 'keyboard focus target depends on empty table-cell geometry'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/flows-in-both-axes.html', 'keyboard focus target depends on table row/column geometry'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/moves-across-table-sections.html', 'keyboard focus target depends on table section layout'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/relayout-before-navigation.html', 'keyboard focus target depends on updated table layout'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/row-', 'keyboard focus target depends on rendered table row geometry'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/rowspan.html', 'keyboard focus target depends on spanning table-cell geometry'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/simple-case', 'keyboard focus target depends on table row/column geometry'),
    ('html/interaction/focus/focusgroup/tentative/grid-navigation/wraps-in-both-axes.html', 'keyboard focus target depends on table row/column geometry'),
    # Keep fallback-to-dom-order.html: its expected order is the DOM order.
    ('html/interaction/focus/focusgroup/tentative/reading-flow-navigation/explicit-visual-reordering.html', 'keyboard focus target depends on visual flex layout order'),
    ('html/interaction/focus/focusgroup/tentative/reading-flow-navigation/flex-visual-order-basic.html', 'keyboard focus target depends on visual flex layout order'),
    ('html/interaction/focus/focusgroup/tentative/reading-flow-navigation/nested-containers.html', 'keyboard focus target depends on nested visual layout order'),
    ('html/interaction/focus/focusgroup/tentative/reading-flow-navigation/partial-reordering.html', 'keyboard focus target depends on visual layout order'),
    ('html/interaction/focus/focusgroup/tentative/reading-flow-navigation/simple-mixed.html', 'keyboard focus target depends on visual flex layout order'),
    # Upstream moved these out of tentative/ (WPT 2358bd4835, the 2026-11-14 update): the same files.
    ('shadow-dom/focus-navigation/tentative/focus-navigation-scroller-', 'focus target depends on a scrollable box'),
    ('shadow-dom/focus-navigation/tentative/focus-scroller-layout-update.html', 'focus target changes when layout creates a scrollable box'),

    ('html/semantics/interactive-elements/the-details-element/closed-details-layout-apis.tentative.html', 'asserts closed-details getBoundingClientRect geometry'),

    # Screen Orientation files whose every subtest needs lock() to succeed - a device that can lock the screen
    # orientation (hardware): on wpt.fyi's aligned stable run a3830cd8f7, Chrome 158 and Firefox 160 reject
    # lock() with NotSupportedError ("not available on this device") and Safari 27.2 has no lock(), so all
    # three pass none of them (lane tpw, 2026-11-22).
    ('screen-orientation/active-lock.html', 'needs a device that can lock the orientation: 0/3 in all three browsers'),
    ('screen-orientation/event-before-promise.html', 'needs a device that can lock the orientation: 0/1 in all three browsers'),
    ('screen-orientation/lock-unlock-check.html', 'needs a device that can lock the orientation: 0/2 in all three browsers'),
    ('screen-orientation/nested-documents.html', 'needs a device that can lock the orientation: 0/2 in all three browsers'),
    ('screen-orientation/onchange-event-subframe.html', 'needs a device that can lock the orientation: 0/2 in all three browsers'),
    ('screen-orientation/onchange-event.html', 'needs a device that can lock the orientation: 0/2 in all three browsers'),
    # Both subtests need lock() past step 3: the first locks in fullscreen (0/2 in all three), the second wants
    # SecurityError from an iframe's lock() where the current spec rejects NotSupportedError at step 3 on a UA
    # without lock support and NotAllowedError at step 4's pre-lock check. Crane = the spec + Chrome 158 (both
    # NotSupportedError); only Firefox 160 passes the iframe subtest; Safari 27.2 has no lock(). On a UA that
    # cannot lock it tests nothing reachable (the integrator, 2026-11-22 1:08 AM ET).
    ('screen-orientation/fullscreen-interactions.html', 'needs a device that can lock the orientation: its iframe subtest asserts a pre-spec SecurityError'),
    # Pointer Lock files that fewer than two browsers pass whole (wpt.fyi stable, the aligned runs of 2026-12-18: Chrome 160,
    # Firefox 162, Safari 27.3).
    ('pointerlock/pointerlock_api_behavior.html', 'Chrome alone passes both subtests (Firefox 1/2, Safari 1/2): how pointerlockchange is made'),
    ('pointerlock/pointerlock_unadjustedMovement.html', 'Safari alone passes it: a request with unadjustedMovement'),
    ('pointerlock/pointerlock_unadjustedMovement_update.html', 'no browser passes it (0/2 three times): a request that changes unadjustedMovement while the lock is held'),
    ('pointerlock/pointerlock_wheel_event_outside_target.html', 'no browser passes both subtests (Chrome 1/2, Firefox 0/2, Safari 0/2): a wheel over another element than the locked one'),

    ('dom/nodes/moveBefore/selection-preserve.html', 'pointer drag sets a visual text selection using clientWidth/clientHeight coordinates'),
    ('dom/ranges/tentative/OpaqueRange-geometry-', 'asserts text range getClientRects/getBoundingClientRect geometry'),
    ('dom/ranges/tentative/OpaqueRange-highlightsFromPoint.html', 'asserts range hit-testing using getBoundingClientRect coordinates'),
    ('shadow-dom/Document-caretPositionFromPoint.tentative.html', 'asserts caretPositionFromPoint from measured coordinates'),
    ('html/semantics/forms/the-select-element/select-popover-position-with-zoom.tentative.html', 'asserts picker getBoundingClientRect positions under zoom'),
    ('html/semantics/forms/the-select-element/select-many-options.tentative.html', 'asserts picker getBoundingClientRect edges against viewport height'),
    ('html/semantics/the-button-element/command-and-commandfor/on-scroll-behavior.tentative.html', 'asserts scrollTop/scrollLeft positions and scroll-event behavior'),
    ('selection/select-end-of-line-image.tentative.html', 'pointer hit-testing selects the visual end of a rendered line'),
    ('selection/selection-direction-on-double-click.tentative.html', 'double-click selection requires text-position hit-testing'),
    ('selection/selection-direction-on-triple-click.tentative.html', 'triple-click selection requires text-position hit-testing'),

    # Proposals and things not shipping.
    ('dom/parts/',             'DOM Parts proposal'),
    ('dom/xslt/',              'XSLT'),
    # Tentative filenames are reviewed by behavior, not excluded wholesale.
    # moveBefore is in the DOM Standard and ships in Chrome and Firefox;
    # its DOM/state-preservation tests belong here (geometry exceptions above).
    ('html/semantics/popovers/',           'not in 0.1'),
    ('html/semantics/permission-element/', 'not in 0.1'),
    ('html/semantics/interestfor/',        'not in 0.1'),
    ('html/browsers/browsing-the-web/read-media/', 'media'),

    # Networking corners.
    # The WebSocketInit option bag (and its targetAddressSpace member) is
    # whatwg/websockets#76, still open; no stable browser ships it (wpt.fyi
    # 2026-10-17: Chrome 155, Firefox 158 and Safari 27 pass 0 of 2 and 0 of 6
    # in every variant; only Chrome 158 dev's experimental run passes).
    # Re-include when the PR merges or a stable browser ships it.
    ('websockets/constructor/option-bag.any.js',           'WebSocketInit, unmerged whatwg/websockets#76'),
    ('websockets/constructor/target-address-space.any.js', 'WebSocketInit, unmerged whatwg/websockets#76'),
    # The editable combobox (<input list> with appearance:base) exists only in
    # Open UI's explainer (the file's only rel=help is
    # open-ui.org/components/combobox.explainer); HTML has no text for it, and
    # its siblings exercise the same explainer-only feature. No browser passes
    # option-attributes (wpt.fyi 23b0b89b1a, 2026-10-18: Chrome, Firefox and Safari fail
    # "Datalist should open after focusing input"; Edge 0 of 1). Codex row 72
    # Q7. Re-include when HTML specifies it or a stable browser ships it.
    ('html/semantics/forms/customizable-combobox/',
     'editable combobox, Open UI explainer only'),
    # Restoring a <select multiple>'s selectedcontent after a history
    # traversal: HTML's "update a select's descendant selectedcontent
    # elements" step 1 returns when the select has multiple, and the file says
    # itself that form control restoration is not specified (rel=help
    # whatwg/html#9799). No browser passes its first assertion (Chrome, Firefox
    # and Safari, 2026-10-18). Codex row 72 Q8. Re-include when HTML specifies
    # selectedcontent for multiple selects.
    ('html/semantics/forms/the-select-element/customizable-select-multiple-popup/selectedcontent-multiple-restore.optional.html',
     'selectedcontent for select multiple, unspecified'),
    # Two .optional customizable-select files (WPT's .optional: behaviour the spec allows but does not
    # require) that lane sel1 batch 1 did not implement: the picker's event sequence and its dialog-mode
    # focus. The user, 2026-11-14 6:00 PM ET ("1 skip"): not part of the 0.1 gate. Re-include when the
    # customizable select's picker work takes them up.
    ('html/semantics/forms/the-select-element/customizable-select/select-events.optional.html',
     'optional picker event sequence, not in the 0.1 gate (the user, 2026-11-14)'),
    ('html/semantics/forms/the-select-element/customizable-select/select-dialog-mode-focus.optional.html',
     'optional picker dialog-mode focus, not in the 0.1 gate (the user, 2026-11-14)'),
    # Needs Gecko's test preference dom.serviceWorkers.testUpdateOverOneDay
    # ("treat all registrations as older than 24 hours", the file's opening
    # comment); there is no WebDriver or testdriver way to set it, and Chrome,
    # Firefox and Safari all time out on wpt.fyi (2026-10-18). Lane sw1-b8.
    # Re-include if a testdriver hook for the update clock appears.
    ('service-workers/service-worker/update-after-oneday.https.html',
     'needs a Gecko-only test preference'),

    ('clear-site-data/executionContexts.sub.html',
     'the reload of an origin\'s browsing contexts: Chrome 0/2, Firefox 0/2, Safari 0/2'),
    # svg/: a file is in when two of the three browsers pass it whole ([ruling parse2-88]; wpt.fyi's aligned runs at
    # 378208ebc4: Chrome 159.0.8154.112, Firefox 162.0.1, Safari 27.3). These are the ones that fewer do; the
    # tentative ones among them are out by the blanket rule above. What each browser passes is beside each.
    ('svg/animations/animateMotion-calcMode-discrete-path-curves.html',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1, Safari 0/1'),
    ('svg/animations/repeatn-remove-add-animation.html',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1, Safari 0/1'),
    ('svg/animations/seeking-events-7.html',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1 and a timeout, Safari 0/1'),
    ('svg/animations/seeking-events-8.html',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1 and a timeout, Safari 0/1'),
    ('svg/animations/svglength-additive-by-7.html',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1, Safari 0/1'),
    ('svg/animations/svglength-additive-by-8.html',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1, Safari 0/1'),
    ('svg/linking/scripted/a.ping-functionality.html',
     'Chrome alone passes it whole: Chrome 3/3, Firefox 1/3, Safari 0/3'),
    ('svg/linking/scripted/a.target-dynamic-update.html',
     'Chrome alone passes it whole: Chrome 4/4, Firefox 3/4, Safari 1/4'),
    ('svg/painting/parsing/stroke-dashoffset-valid.svg',
     'Chrome alone passes it whole: Chrome 9/9, Firefox 4/9, Safari 8/9'),
    ('svg/painting/parsing/stroke-width-valid.svg',
     'Chrome alone passes it whole: Chrome 10/10, Firefox 5/10, Safari 9/10'),
    ('svg/path/property/getComputedStyle.svg',
     'Chrome alone passes it whole: Chrome 8/8, Firefox 6/8, Safari 0/8'),
    ('svg/path/property/serialization.svg',
     'Chrome alone passes it whole: Chrome 16/16, Firefox 8/16, Safari 0/16'),
    ('svg/shapes/scripted/stroke-dashes-hit-at-high-scale.svg',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1, Safari 0/1'),
    ('svg/struct/scripted/svg-checkIntersection-002.svg',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1, Safari 0/1'),
    ('svg/struct/scripted/svg-getIntersectionList-005.svg',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1, Safari 0/1'),
    ('svg/struct/scripted/svg-getIntersectionList-006.svg',
     'Chrome alone passes it whole: Chrome 1/1, Firefox 0/1, Safari 0/1'),
    ('svg/text/scripted/lengthadjust-char-positions.html',
     'Chrome alone passes it whole: Chrome 7/7, Firefox 6/7, Safari 4/7'),
    ('svg/types/scripted/SVGAngle-valueAsString.html',
     'Chrome alone passes it whole: Chrome 4/4, Firefox 1/4, Safari 1/4'),
    ('svg/animations/animate-css-xml-attributeType.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/animations/animateMotion-base.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/animations/animateMotion-circle.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/animations/animateMotion-ellipse.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/animations/animateMotion-line.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/animations/animateMotion-rect.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/animations/svgangle-animation-unitType.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/animations/svglengthlist-animation-unitType.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/embedded/attr-image-fetchpriority.optional.html',
     'Firefox alone passes it whole: Chrome 0/2, Firefox 2/2, Safari 0/2'),
    ('svg/embedded/image-referrerpolicy-reflection.html',
     'Firefox alone passes it whole: Chrome 0/12, Firefox 12/12, Safari 0/12'),
    ('svg/historical.html',
     'Firefox alone passes it whole: Chrome 66/68, Firefox 68/68, Safari 65/68'),
    ('svg/interact/scripted/defer-01.svg',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/interact/scripted/module-01.svg',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/interact/scripted/script-crossorigin-reflection.html',
     'Firefox alone passes it whole: Chrome 0/8, Firefox 8/8, Safari 0/8'),
    ('svg/interact/scripted/script-referrerpolicy-idl.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/interact/scripted/script-referrerpolicy.html',
     'Firefox alone passes it whole: Chrome 1/3, Firefox 3/3, Safari 1/3'),
    ('svg/linking/scripted/a-hyperlinkutils-getter.html',
     'Firefox alone passes it whole: Chrome 0/30, Firefox 30/30, Safari 0/30'),
    ('svg/linking/scripted/a.hyperlink-getter-01.svg',
     'Firefox alone passes it whole: Chrome 0/3, Firefox 3/3, Safari 0/3'),
    ('svg/linking/scripted/href-animate-element.html',
     'Firefox alone passes it whole: Chrome 3/4, Firefox 4/4, Safari 1/4 and a timeout'),
    ('svg/linking/scripted/href-mpath-element.html',
     'Firefox alone passes it whole: Chrome 2/3, Firefox 3/3, Safari 1/3 and a timeout'),
    ('svg/path/interfaces/getPathData-css-d-vs-attribute.html',
     'Firefox alone passes it whole: Chrome 0/2, Firefox 2/2, Safari 0/2'),
    ('svg/path/interfaces/getPathData-detached-element.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/path/interfaces/getPathData-during-smil-animation.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/path/interfaces/getPathData-during-web-animation.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/path/interfaces/getPathData-empty-or-missing-d.html',
     'Firefox alone passes it whole: Chrome 0/2, Firefox 2/2, Safari 0/2'),
    ('svg/path/interfaces/getPathData-malformed-d.html',
     'Firefox alone passes it whole: Chrome 0/2, Firefox 2/2, Safari 0/2'),
    ('svg/path/interfaces/getPathData-normalize.html',
     'Firefox alone passes it whole: Chrome 0/6, Firefox 6/6, Safari 0/6'),
    ('svg/path/interfaces/getPathData-segments.html',
     'Firefox alone passes it whole: Chrome 0/8, Firefox 8/8, Safari 0/8'),
    ('svg/path/interfaces/getPathSegmentAtLength-boundaries.html',
     'Firefox alone passes it whole: Chrome 0/3, Firefox 3/3, Safari 0/3'),
    ('svg/path/interfaces/getPathSegmentAtLength-detached-element.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/path/interfaces/getPathSegmentAtLength-during-animation.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/path/interfaces/getPathSegmentAtLength-invalid.html',
     'Firefox alone passes it whole: Chrome 3/5, Firefox 5/5, Safari 3/5'),
    ('svg/path/interfaces/getPathSegmentAtLength-segments.html',
     'Firefox alone passes it whole: Chrome 0/9, Firefox 9/9, Safari 0/9'),
    ('svg/path/interfaces/setPathData-during-animation.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/path/interfaces/setPathData-malformed.html',
     'Firefox alone passes it whole: Chrome 0/93, Firefox 93/93, Safari 0/93'),
    ('svg/path/interfaces/setPathData-mutation-observer.html',
     'Firefox alone passes it whole: Chrome 0/5, Firefox 5/5, Safari 0/5'),
    ('svg/path/interfaces/setPathData-overrides-d.html',
     'Firefox alone passes it whole: Chrome 0/3, Firefox 3/3, Safari 0/3'),
    ('svg/path/interfaces/setPathData-plain-object.html',
     'Firefox alone passes it whole: Chrome 0/5, Firefox 5/5, Safari 0/5'),
    ('svg/path/interfaces/setPathData-segment-types.html',
     'Firefox alone passes it whole: Chrome 0/17, Firefox 17/17, Safari 0/17'),
    ('svg/path/property/d-interpolation-relative-absolute.svg',
     'Firefox alone passes it whole: Chrome 54/56, Firefox 56/56, Safari 0/56'),
    ('svg/path/property/d-interpolation-single.svg',
     'Firefox alone passes it whole: Chrome 106/126, Firefox 126/126, Safari 0/126'),
    ('svg/struct/scripted/SVGSVGElement-currentTranslate.html',
     'Firefox alone passes it whole: Chrome 6/7, Firefox 7/7, Safari 6/7'),
    ('svg/struct/scripted/element-symbol.html',
     'Firefox alone passes it whole: Chrome 5/6, Firefox 6/6, Safari 5/6'),
    ('svg/struct/scripted/switch_reentrant_removal.html',
     'Firefox alone passes it whole: Chrome 0/1, Firefox 1/1, Safari 0/1'),
    ('svg/types/scripted/SVGAnimatedNumber-invalid-values.html',
     'Firefox alone passes it whole: Chrome 109/129, Firefox 129/129, Safari 113/129'),
    ('svg/types/scripted/SVGGeometryElement.getTotalLength-01.svg',
     'Firefox alone passes it whole: Chrome 4/6, Firefox 6/6, Safari 4/6'),
    ('svg/types/scripted/SVGGraphicsElement.getBBox-05.html',
     'Firefox alone passes it whole: Chrome 7/15, Firefox 15/15, Safari 6/15'),
    ('svg/types/scripted/SVGGraphicsElement.getBBox-09.html',
     'Firefox alone passes it whole: Chrome 10/24, Firefox 24/24, Safari 19/24'),
    ('svg/types/scripted/SVGList-identity-across-attribute-change.html',
     'Firefox alone passes it whole: Chrome 5/17, Firefox 17/17, Safari 8/17'),
    ('svg/types/scripted/SVGList-reflected-attribute-synchronize.html',
     'Firefox alone passes it whole: Chrome 31/81, Firefox 81/81, Safari 42/81'),
    ('svg/animations/animateMotion-rotate-angle.html',
     'Safari alone passes it whole: Chrome 5/8, Firefox 7/8, Safari 8/8'),
    ('svg/geometry/parsing/height-attribute-invalid.svg',
     'Safari alone passes it whole: Chrome 4/7, Firefox 0/7, Safari 7/7'),
    ('svg/geometry/parsing/width-attribute-invalid.svg',
     'Safari alone passes it whole: Chrome 4/7, Firefox 0/7, Safari 7/7'),
    ('svg/types/scripted/SVGAnimatedEnumeration-initial-values.html',
     'Safari alone passes it whole: Chrome 48/50, Firefox 48/50, Safari 50/50'),
    ('svg/types/scripted/SVGAnimatedEnumeration-invalid-values.html',
     'Safari alone passes it whole: Chrome 50/52, Firefox 50/52, Safari 52/52'),
    ('svg/types/scripted/SVGAnimatedEnumeration-keywords.html',
     'Safari alone passes it whole: Chrome 30/32, Firefox 30/32, Safari 32/32'),
    ('svg/types/scripted/SVGGraphicsElement.getBBox-06.html',
     'Safari alone passes it whole: Chrome 3/5, Firefox 3/5, Safari 5/5'),
    ('svg/types/scripted/SVGGraphicsElement.getBBox-07.html',
     'Safari alone passes it whole: Chrome 38/49, Firefox 44/49, Safari 49/49'),
    ('svg/types/scripted/SVGLength-px.html',
     'Safari alone passes it whole: Chrome 7/10, Firefox 7/10, Safari 10/10'),
    ('svg/animations/seek-repeat-event-condition.html',
     'no browser passes it whole: Chrome 0/1 and a timeout, Firefox 0/1 and a timeout, Safari 0/1 and a timeout'),
    ('svg/animations/svgpath-animation-invalid-value-2.html',
     'no browser passes it whole: Chrome 0/1, Firefox 0/1, Safari 0/1'),
    ('svg/idlharness.window.js',
     'no browser passes it whole: Chrome 1655/1685, Firefox 1658/1685, Safari 1646/1685'),
    ('svg/interact/scripted/tabindex-focus-flag.svg',
     'no browser passes it whole: Chrome 34/39, Firefox 33/39, Safari 38/39'),
    ('svg/linking/scripted/a-hyperlinkutils-getter-setter.html',
     'no browser passes it whole: Chrome 2/45, Firefox 31/45, Safari 3/45'),
    ('svg/painting/parsing/stroke-linejoin-valid.svg',
     'no browser passes it whole: Chrome 3/5, Firefox 3/5, Safari 3/5'),
    ('svg/path/interfaces/SVGPathSegment.svg',
     'no browser passes it whole: Chrome 0/10, Firefox 8/10, Safari 0/10'),
    ('svg/path/interfaces/getPathSegmentAtLength-clamping.html',
     'no browser passes it whole: Chrome 0/2, Firefox 1/2, Safari 0/2'),
    ('svg/styling/css-var-dom-interface.html',
     'no browser passes it whole: Chrome 7/9, Firefox 2/9, Safari 2/9'),
    ('svg/styling/presentation-attributes-irrelevant.html',
     'no browser passes it whole: Chrome 56/58, Firefox 56/58, Safari 58/59'),
    ('svg/styling/presentation-attributes-relevant.html',
     'no browser passes it whole: Chrome 67/69, Firefox 67/69, Safari 67/69'),
    ('svg/styling/presentation-attributes-unknown.html',
     'no browser passes it whole: Chrome 56/58, Firefox 56/58, Safari 58/59'),
    ('svg/styling/required-properties.svg',
     'no browser passes it whole: Chrome 80/82, Firefox 80/82, Safari 81/82'),
    ('svg/scripted/attr-script-fetchpriority.optional.html',
     'no browser has a result'),
    ('svg/text/parsing/shape-inside-invalid.svg',
     'no browser has a result'),
    ('svg/text/parsing/shape-inside-valid.svg',
     'no browser has a result'),
    ('svg/text/parsing/shape-subtract-invalid.svg',
     'no browser has a result'),
    ('svg/text/parsing/shape-subtract-valid.svg',
     'no browser has a result'),

    # Tests no engine can pass as written: they time out in Chrome, Firefox and
    # Safari (wpt.fyi 2026-09-30) because of the test, not a missing feature.
    # Each has an upstream issue; re-include when it is fixed and the WPT
    # snapshot has the fix.
    ('html/browsers/history/the-history-interface/traverse_the_history_1.html',
     'never completes: start_test_wait() has no caller in the automated test - wpt#63098'),
    ('html/browsers/history/the-history-interface/traverse_the_history_write_after_load_1.html',
     'never completes (start_test_wait), and expects document.open() to add a history entry, removed by whatwg/html#3946 - wpt#63098'),
    ('html/browsers/history/the-history-interface/joint_session_history/002.html',
     'expects document.open() to add a history entry and fire pageshow, removed by whatwg/html#3946 - wpt#63099'),
    ('html/browsers/history/the-location-interface/location_replace_session_history.html',
     'only completes if an iframe document is restored from session history without reloading (optional bfcache; times out in Servo too) - wpt#63100'),
    # Broken upstream: a missing comma after [0x203f, 0x2040] in its range table
    # makes the script throw before most cases run, so Chrome, Firefox and
    # Safari all ERROR (wpt.fyi 15/15 E; still on WPT master 2026-10-27). The
    # user dropped it (2026-10-27); Codex row 127's corrected copy,
    # tests/wpt/crane/cp1-non-ascii-codepoints.html, is the real test.
    ('css/css-syntax/non-ascii-codepoints.html',
     'broken upstream (missing comma in its code point range table; all three browsers ERROR) - the corrected copy is crane/cp1-non-ascii-codepoints.html'),
    # Outside the user's 0.1 line (a ratified spec and >= 1 shipping browser): it
    # asserts document.permissionsPolicy.features(), which no browser ships
    # (wpt.fyi 0/1 in Chrome, Firefox and Safari; Chrome exposes only the old
    # document.featurePolicy). The spec is deciding between renaming the API
    # back to featurePolicy (webappsec-permissions-policy#582) and removing it
    # (#600). Dropped by the user 2026-10-27; revisit when that resolves.
    ('fetch/fetch-later/permissions-policy/deferred-fetch-supported-by-permissions-policy.window.js',
     'needs document.permissionsPolicy, which no browser ships (spec PRs #582/#600 pending)'),
    # Needs the background-sync permission (test_driver.set_permission fails
    # before fetchLater runs). Background Synchronization is a WICG draft that
    # only Chrome ships - outside the 0.1 line (ratified spec + one shipping
    # browser). Dropped by the user 2026-10-28 (Codex row 126 Q70).
    ('fetch/fetch-later/send-on-deactivate-with-background-sync.https.window.js',
     'needs Background Sync, a WICG draft only Chrome ships; dropped by the user 2026-10-28'),
    # Its abort-reason case waits for the service worker to see the page's
    # abort while its respondWith() promise is pending, and that promise
    # resolves only in the abort listener. ServiceWorker "Handle Fetch" waits
    # for respondWith (step 16) before it signals abort (step 20), so the case
    # deadlocks by the spec itself: Chrome, Firefox and Safari all time out
    # (wpt.fyi df642c4142; Firefox's meta marks it expected TIMEOUT). The
    # ordering is open upstream as w3c/ServiceWorker#1544 (since 2020). The
    # user's call for 0.1 (2026-10-17): exclude; re-include when #1544 is
    # resolved and the test follows it.
    ('fetch/api/abort/serviceworker-intercepted.https.html',
     'abort reason during a pending respondWith: deadlocks by the spec step order in every browser - w3c/ServiceWorker#1544'),

    # Inside the tier 1 and tier 2 suites: what needs layout, a feature excluded
    # elsewhere, or a human.
    ('content-security-policy/webrtc/', 'WebRTC is out of scope'),
    ('content-security-policy/xslt/',   'XSLT is out of scope (as dom/xslt/)'),
    ('content-security-policy/plugin-types/', 'plugins do not exist'),
    # The integrator's rulings on lane csp1's 0.1-blocker triage (2026-11-18, 2:56 PM ET). CSP files whose
    # subject is a feature the worklist leaves out, as webrtc/ above:
    # - WebTransport: webtransport/ is not in the worklist, and a real WebTransport needs HTTP/3; each file
    #   needs `new WebTransport(...)` with working ready/closed promises (Crane's interface is a generated
    #   stub). Chrome 157, Firefox 160 and Safari 27.2 pass 2/3, 2/2, 2/3.
    ('content-security-policy/connect-src/connect-src-webtransport-allowed.sub.https.html',
     'WebTransport is out of scope (webtransport/ is not in the worklist; the integrator, 2026-11-18)'),
    ('content-security-policy/connect-src/connect-src-webtransport-blocked.sub.https.html',
     'WebTransport is out of scope (webtransport/ is not in the worklist; the integrator, 2026-11-18)'),
    ('content-security-policy/connect-src/connect-src-webtransport-hashes.sub.https.html',
     'WebTransport is out of scope (webtransport/ is not in the worklist; the integrator, 2026-11-18)'),
    # - Web Audio: webaudio/ is not in the worklist; these two need an AudioWorkletNode whose port talks to
    #   its processor's (Crane's AudioWorkletNode is a generated stub). The worklet's own CSP checks are
    #   covered elsewhere in content-security-policy/ (worklet imports, AudioWorklet addModule).
    ('content-security-policy/script-src/audioworklet-eval-blocked.https.html',
     'needs AudioWorkletNode and its port: Web Audio is out of scope (the integrator, 2026-11-18)'),
    ('content-security-policy/script-src/audioworklet-trusted-types-eval-blocked.https.html',
     'needs AudioWorkletNode and its port: Web Audio is out of scope (the integrator, 2026-11-18)'),
    # The integrator's ruling on lane net2's triage (2026-11-18, 5:22 PM ET), as the two above: transferring a
    # stream to an AudioWorkletProcessor needs an AudioWorkletNode whose port talks to its processor's (Chrome 158
    # and Firefox 160 pass 3/3, Safari 27.2 0/3); the transferable-streams files that need no Web Audio stay.
    ('streams/transferable/audioworklet.https.html',
     'needs AudioWorkletNode and its port: Web Audio is out of scope (the integrator, 2026-11-18)'),
    # The integrator's rulings on lane blk5's 0.1-gate triage (2026-11-20, 1:10 PM ET), each under the scope
    # line. Web Audio moved to 0.2 (the user, 2026-11-20): the AudioWorklet files and a service worker file
    # whose subject is an <audio> element fed through AudioContext.createMediaElementSource into a
    # ScriptProcessorNode (Chrome 157 and Firefox 160 pass 1/1, Safari 27.2 times out).
    ('fetch/metadata/generated/audioworklet.https.sub.html',
     'AudioWorklet: Web Audio is 0.2 (the user, 2026-11-20; the integrator, lane blk5)'),
    ('hr-time/audioworklet.https.html',
     'AudioWorklet: Web Audio is 0.2 (the user, 2026-11-20; the integrator, lane blk5)'),
    ('webidl/ecmascript-binding/es-exceptions/DOMException-audioworklet.https.html',
     'AudioWorklet: Web Audio is 0.2 (the user, 2026-11-20; the integrator, lane blk5)'),
    ('service-workers/service-worker/fetch-audio-tainting.https.html',
     'AudioContext.createMediaElementSource + ScriptProcessorNode: Web Audio is 0.2 (the integrator, lane blk5)'),
    # - MediaSource Extensions, 0.2 media: a blob: URL made from a MediaSource.
    ('fetch/api/basic/mediasource.window.js',
     'needs a MediaSource (MSE): 0.2 media (the integrator, 2026-11-20, lane blk5)'),
    # - XSLT is out of scope (as dom/xslt/): an <?xml-stylesheet?> transform's base URL.
    ('service-workers/service-worker/xsl-base-url.https.html',
     'XSLT is out of scope (as dom/xslt/; the integrator, 2026-11-20, lane blk5)'),
    # - Compression Dictionary Transport (fetch/compression-dictionary/ is not in the worklist; only Chrome
    #   ships it: Chrome 157 2/2, Firefox 160 and Safari 27.2 0/2).
    ('resource-timing/encoded-body-size-cached.https.html',
     'Compression Dictionary Transport: its directory is outside the worklist, 0.2 (the integrator, 2026-11-20, lane blk5)'),
    # - Media Capture: canvas.captureStream() and a MediaStreamTrack transferred to a service worker
    #   (transferable tracks are mediacapture-extensions, Safari only; Chrome 157 and Firefox 160 throw
    #   DataCloneError). mediacapture-* is not in the worklist.
    ('service-workers/service-worker/ServiceWorkerGlobalScope/error-message-event.https.html',
     'needs canvas.captureStream() and a transferable MediaStreamTrack: Media Capture is 0.2 (the integrator, 2026-11-20, lane blk5)'),
    # - CSS Forms 1's appearance: base for <input> ships in no stable browser (Chrome only behind a flag:
    #   Chrome 157, Firefox 160 and Safari 27.2 fail both at the first base-appearance assertion), and the
    #   expectations differ from the ED's Appendix A (lane css2's upstream draft).
    ('css/css-forms/input-file-base-appearance-computed.html',
     'appearance: base for <input>: shipped by no stable browser (the integrator, 2026-11-20, lane blk5)'),
    ('css/css-forms/input-text-base-appearance-computed-style.html',
     'appearance: base for <input>: shipped by no stable browser (the integrator, 2026-11-20, lane blk5)'),
    # - Behaviour removed from HTML in 2018: document.open() no longer unloads the document (whatwg/html's
    #   document.open() simplification), and every browser dropped it, so no conforming engine reaches the
    #   expected "ABCDEFGHIJKLMN" (Chrome 157 "ABGLMN", Firefox 160 "ABGHIJKLMN" = Crane, Safari 27.2 TIMEOUT).
    ('html/browsers/browsing-the-web/unloading-documents/004.html',
     'tests document.open() unloading the document, removed from HTML in 2018 (the integrator, 2026-11-20, lane blk5)'),
    # - filesystem: URLs: the File API: Directories and System, a W3C Working Group Note (2014) that was
    #   never ratified; only Chrome ships webkitRequestFileSystem (Firefox 160 and Safari 27.2 fail both
    #   files as Crane does).
    ('content-security-policy/generic/filesystem-urls-do-not-match-self.sub.html',
     'filesystem: URLs are an abandoned W3C Note, not ratified (the integrator, 2026-11-18)'),
    ('content-security-policy/generic/filesystem-urls-match-filesystem.sub.html',
     'filesystem: URLs are an abandoned W3C Note, not ratified (the integrator, 2026-11-18)'),
    ('workers/non-automated/',       'requires a human'),

    # COOP access reports that need the Report-To header (the integrator's ruling, 2026-11-05, lane coi2):
    # each file reaches its reports only through Report-To (reportToHeaders, resources/test-access-property.js:28
    # for the property-* files). The Reporting spec replaced Report-To with Reporting-Endpoints for documents
    # and Safari ships only Reporting-Endpoints (golden rule 2: the newer spec), so Crane does not implement
    # Report-To. None had a passing subtest in the e7101e588f sweep. Leaves the worklist at coi2's merge.
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-from-coop-page-to-openee_coop-ro.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-from-coop-page-to-openee_coop-ro_cross-origin.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-from-coop-page-to-opener_coop-ro.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-from-coop-page-to-opener_coop-ro_cross-origin.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-from-coop-page-to-other_coop-ro.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-from-coop-page-to-other_coop-ro_cross-origin.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-to-coop-page-from-openee_coop-ro.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-to-coop-page-from-openee_coop-ro_cross-origin.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-to-coop-page-from-opener_coop-ro.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-to-coop-page-from-opener_coop-ro_cross-origin.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-to-coop-page-from-other_coop-ro.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/access-to-coop-page-from-other_coop-ro_cross-origin.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-blur.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-close.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-closed.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-focus.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-frames.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-length.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-location-get.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-location-set.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-opener-get.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-postmessage-1.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-postmessage-2.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-self.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-top.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/property-window.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    ('html/cross-origin-opener-policy/reporting/access-reporting/report-to-both_coop-ro.https.html',
     'reports only through the Report-To header, which the Reporting spec replaced with Reporting-Endpoints'),
    # All three browsers fail it 0/5 (wpt.fyi aligned stable, 2026-11-05): wpt 72ffadcb put Reporting-Endpoints on
    # the page but the COEP report-to on its iframe, so no report reaches the endpoint (lane coi2).
    ('html/cross-origin-embedder-policy/reporting-to-endpoint.https.html',
     'fails 0/5 in Chrome, Firefox and Safari: the endpoint header and the COEP report-to are on different documents'),
    # CSS features no browser ships (lane cssprop1, 2026-11-11; the 11-01 scope
    # line: shipped by at least one browser). Each file fails every subtest in
    # Chrome 157, Firefox 160 and Safari 27.2 (wpt.fyi stable runs 4918833408901120,
    # 4888858429489152, 5440535234609152 at wpt 24ddf405a0, 2026-11-11). The
    # files for the same features that pass everywhere (their -invalid siblings)
    # stay: they assert only that the grammar is rejected.
    ('css/css-borders/corner-shape/corner-block-start-computed.html',
     'the corner-* shorthands (border radius + corner shape): 0/7 in all three; the corner-*-shape longhands ship in Chrome'),
    ('css/css-borders/corner-shape/corner-computed.html',
     'the corner shorthand: 0/17 in all three'),
    ('css/css-borders/corner-shape/corner-top-computed.html',
     'the corner-top shorthand: 0/8 in all three'),
    ('css/css-borders/corner-shape/corner-top-left-computed.html',
     'the corner-top-left shorthand: 0/10 in all three'),
    ('css/css-color/parsing/color-valid-color-layers-function.html',
     'color-layers() (CSS Color 6): 0/170 in all three'),
    ('css/css-link-params/link-parameters-computed.html',
     'link-parameters (Link Parameters draft): 0/12 in all three'),
    ('css/css-properties-values-api/registered-property-ident-function.html',
     'ident() (CSS Values 5): 0/1 in all three'),
    ('css/css-sizing/parsing/size-shorthand.html',
     'size as a width/height shorthand (CSS Sizing 4): 0/12 in all three'),
    # The integrator, 2026-11-12 03:05 UTC: size-valid tests the same Sizing 4
    # shorthand. Chrome's 9/10 is Blink parsing its @page `size` descriptor in
    # element style (no width or height is set), not the shorthand shipping.
    ('css/css-sizing/parsing/size-valid.html',
     'size as a width/height shorthand (CSS Sizing 4): Chrome 9/10 only through its @page size descriptor, Firefox 0/10, Safari 0/10'),
    ('css/css-text/parsing/text-align-all-valid.html',
     'text-align-all: 0/7 in all three'),
    ('css/css-values/ident-function-computed.html',
     'ident() (CSS Values 5): 0/14 in all three'),
    ('css/css-writing-modes/text-combine-upright-parsing-digits-001.html',
     'text-combine-upright: digits <integer>: 0/10 in all three'),
    ('css/css-writing-modes/text-combine-upright-parsing-digits-002.html',
     'text-combine-upright: digits <integer>: 0/12 in all three'),
    # The WPT update to 2358bd4835 (lane wptup1, 2026-11-14; the integrator's rulings under the
    # scope line, 04:5x UTC). Evidence: wpt.fyi aligned stable runs at 2358bd4835 - Chrome
    # 157.0.8103.78 (4786307730243584), Firefox 160.0 (4877168468033536), Safari 27.2
    # (6479119966273536).
    # Not ratified: upstream moved these out of .tentative names into their own directories.
    # None tests only Ed25519/X25519 (those are in Web Cryptography and stay, by their own paths).
    ('WebCryptoAPI/modern-algos/',
     'not ratified: WICG Modern Algorithms draft; re-check when it enters the Web Cryptography spec'),
    ('WebCryptoAPI/secure-curves/',
     'not ratified: WICG Secure Curves draft (X448/Ed448); re-check when it enters the Web Cryptography spec'),
    # Focus order from layout (the reading-flow geometry entries above); its siblings
    # normal.html and source-order-{valid,invalid}.html need no layout and stay.
    # MathML Core 3.6 (w3c/mathml-core#307, #330, #335) gives <a> the referrerpolicy content
    # attribute but no referrerPolicy IDL attribute (MathMLAnchorElement has href, target and
    # HyperlinkElementUtils only), so the getter/setter has no spec text. The navigation tests
    # (referrer-policy/gen/**/mathml-a-tag.http.html) stay.
    ('mathml/relations/html5-tree/a-referrerpolicy-getter-setter.html',
     'MathMLAnchorElement.referrerPolicy is in no spec IDL: 0/1 in all three'),
    # Tentative in fact: no spec change behind it (HTML "close the dialog" moves focus only to a
    # previously focused element; with none, the focus fixup at the next rendering update resets
    # it, not close() itself). Chromium-only behaviour, crbug.com/41284677 (2026-10-25); no
    # whatwg/html PR or issue. 0/1 in all three.
    ('html/semantics/interactive-elements/the-dialog-element/dialog-close-focus-no-previous.html',
     'tentative in fact: expects body focused at close() with no previously focused element; no spec change (crbug 41284677 only)'),
    # CSS features no browser ships (the cssprop1 rule above); their -invalid siblings stay.
    ('css/css-sizing/parsing/max-size-shorthand.html',
     'max-size shorthand (CSS Sizing 4): 0/15 in all three (run 2358bd4835)'),
    ('css/css-sizing/parsing/max-size-valid.html',
     'max-size shorthand (CSS Sizing 4): 0/14 in all three (run 2358bd4835)'),
    ('css/css-sizing/parsing/min-size-shorthand.html',
     'min-size shorthand (CSS Sizing 4): 0/15 in all three (run 2358bd4835)'),
    ('css/css-sizing/parsing/min-size-valid.html',
     'min-size shorthand (CSS Sizing 4): 0/14 in all three (run 2358bd4835)'),
    ('css/css-text/parsing/text-autospace-size-computed.html',
     'text-autospace-size: 0/5 in all three (run 2358bd4835)'),
    ('css/css-text/parsing/text-autospace-size-valid.html',
     'text-autospace-size: 0/4 in all three (run 2358bd4835)'),
    ('css/css-text/parsing/white-space-shorthand-longhands.html',
     'the white-space shorthand setting white-space-trim with its other longhands: 0/19 in all three (run 2358bd4835)'),
    ('css/css-text/parsing/white-space-trim-computed.html',
     'white-space-trim: 0/7 in all three (run 2358bd4835)'),
    ('css/css-text/parsing/white-space-trim-valid.html',
     'white-space-trim: 0/11 in all three (run 2358bd4835)'),
    # Harness infrastructure, not tests.
    ('/support/',                      'support files'),

    # html/infrastructure/ exclusions (surveyed 2026-11-26, lane sab1):
    # - 3 WebCodecs / MSE transfer tests (0.2 media/codecs; MediaSourceHandle is also Safari-only: C 0/1, F 0/1, S 1/1).
    ('html/infrastructure/safe-passing-of-structured-data/transfer-audiodata.html',
     'WebCodecs AudioData transfer: 0.2 media/codecs'),
    ('html/infrastructure/safe-passing-of-structured-data/transfer-videoframe.html',
     'WebCodecs VideoFrame transfer: 0.2 media/codecs'),
    ('html/infrastructure/safe-passing-of-structured-data/transfer-mediasourcehandle.html',
     'MediaSource Extensions ManagedMediaSource handle transfer: 0.2 media (matches fetch/api/basic/mediasource.window.js)'),
    # - NOT excluded (lane gate2, 2026-11-27, audit report-D H6): the 5 query-encoding
    #   files (utf-8, utf-16be, utf-16le, windows-1251, windows-1252). Lane sab1 excluded them
    #   whole as geometry, but only 3 of each file's 16 variants (?include=loading, svg, css)
    #   touch layout or painted images; nested-browsing, submit, base-href, workers,
    #   eventsource, window-open, hyperlink-search, history, xhr, websocket, xml, url and
    #   scheme need none. A file is excluded as geometry only when every subtest needs it.

    ('/resources/',                    'harness resources'),
    ('-manual.',                       'requires a human'),
    ('html/browsers/browsing-the-web/remote-context-helper', 'test infrastructure'),

    # Files that ask where something is, and that Crane cannot answer yet: each with what it needs. The others of
    # their kind joined in December 2026 (GitHub #53, #1167, #1246): a layout answers them.
    ('css/css-images/image-orientation/image-orientation-none-computed-style.html', 'the turn that a picture says of itself (EXIF)'),
    ('css/css-rhythm/computedstyle/block-level-replaced-elements-affected-by-block-step-size.html', 'no browser passes it: 0 of 14'),
    ('css/css-ruby/parsing/ruby-merge-valid.html', 'no browser passes it: 0 of 3'),
    ('css/css-scroll-snap/parsing/scroll-snap-stop-before.html', 'no browser passes it: 0 of 1'),
    ('dom/events/scrolling/scrollend-event-fired-for-mandatory-snap-point-after-load.html', 'scroll snap (CSS Scroll Snap): nothing snaps'),
    ('dom/events/scrolling/scrollend-event-fires-on-visual-viewport.html', 'a pinch that zooms the page: only Chrome passes any of it, 2 of 3'),
    ('dom/events/scrolling/scrollend-event-fires-to-iframe-window.html', 'a press on a scroll bar, and Crane has none'),
    ('dom/events/scrolling/scrollend-with-snap-on-fractional-offset.html', 'scroll snap (CSS Scroll Snap): nothing snaps'),
    ('dom/events/scrolling/wheel-event-transactions-basic.html', 'a wheel that keeps its first target from one action of the driver to the next, which only Firefox does in each case'),
    ('dom/events/scrolling/wheel-event-transactions-target-elements.html', 'a wheel that keeps its first target from one action of the driver to the next, which only Firefox does in each case'),
    ('dom/events/scrolling/wheel-event-transactions-target-resize.html', 'a wheel that keeps its first target from one action of the driver to the next, which only Firefox does in each case'),
    ('html/browsers/browsing-the-web/scroll-to-fragid/scroll-position-vertical-lr.html', 'the lines of a vertical writing mode, which the layout has not'),
    ('html/browsers/browsing-the-web/scroll-to-fragid/scroll-position-vertical-rl.html', 'the lines of a vertical writing mode, which the layout has not'),
    ('html/semantics/embedded-content/the-video-element/video-loading-lazy-load-when-visible.html', 'a decoder for WebM'),
    ('html/semantics/forms/the-select-element/customizable-select-listbox/select-listbox-home-end-pagedown-pageup.optional.html', 'the parts of a customizable select, which only Chrome has whole'),
    ('html/semantics/forms/the-select-element/customizable-select/select-accessibility-minimum-target-size.html', 'the parts of a customizable select, which only Chrome has whole'),
    ('html/semantics/forms/the-select-element/customizable-select/selectedcontent-list-box-pick.html', 'a press on a row of a list box, and the layout has no rows of one; only Safari passes it'),
    ('html/semantics/forms/the-select-element/select-multiple-resize-does-not-autoscroll.html', 'the rows of a list box, which only Chrome passes'),
    ('mathml/relations/html5-tree/content-editable.html', 'the layout of MathML'),
    ('mathml/relations/html5-tree/display-1.html', 'the layout of MathML'),
    ('mathml/relations/html5-tree/integration-point-4.html', 'the layout of MathML'),
    ('mathml/relations/html5-tree/integration-point-5.html', 'the layout of MathML'),
    ('navigation-api/scroll-behavior/after-transition-reload.html', 'scroll anchoring (CSS Scroll Anchoring), which Safari has not either'),
    ('navigation-api/scroll-behavior/manual-scroll-reload.html', 'scroll anchoring (CSS Scroll Anchoring), which Safari has not either'),
    ('resize-observer/observe-012.html', 'the block and inline sizes of a vertical writing mode, which the layout has not'),
    ('resize-observer/observe-013.html', 'the block and inline sizes of a vertical writing mode, which the layout has not'),
    ('resize-observer/observe-014.html', 'the block and inline sizes of a vertical writing mode, which the layout has not'),
    ('resize-observer/scrollbars.html', 'the room that a scroll bar takes'),
    ('selection/drag-out-of-floated-content.html', 'only Chrome passes it'),
    ('shadow-dom/execcommand-insertList-in-shadow.html', 'a br between the lines of a list that is toggled off, as in Chrome and Firefox; here each is a div, as the specification and editing/run/insertunorderedlist.html have it'),
    ('shadow-dom/focus-navigation/reading-flow/carousel-grid-order.html', 'reading-flow, which only Chrome has'),
    ('shadow-dom/focus-navigation/reading-flow/flex-visual-order.html', 'reading-flow of a reversed row, which only Chrome has'),
    ('shadow-dom/focus-navigation/reading-flow/grid-columns-fragmentation.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-columns.html', 'reading-flow over a grid (GitHub #512), which only Chrome has'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-column-reading-flow-003.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-column-reading-flow-004.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-column-reading-flow-006.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-column-reading-flow-007.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-column-reading-flow-008.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-column-reading-flow-010.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-column-reading-flow-011.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-column-reading-flow-013.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-row-reading-flow-001.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-row-reading-flow-002.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-row-reading-flow-003.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-lanes-row-reading-flow-004.html', 'reading-flow over grid lanes or columns, which the layout has not; no browser or only Chrome passes it'),
    ('shadow-dom/focus-navigation/reading-flow/grid-order-across-scopes.html', 'reading-flow over a grid (GitHub #512), which only Chrome has'),
    ('shadow-dom/focus-navigation/reading-flow/grid-order-on-shadow-host.html', 'reading-flow over a grid (GitHub #512), which only Chrome has'),
    ('shadow-dom/focus-navigation/reading-flow/grid-order-with-position-absolute.html', 'reading-flow over a grid (GitHub #512), which only Chrome has'),
    ('shadow-dom/focus-navigation/reading-flow/grid-order-with-position-fixed.html', 'reading-flow over a grid (GitHub #512), which only Chrome has'),
    ('shadow-dom/focus-navigation/reading-flow/grid-order-with-slots.html', 'reading-flow over a grid (GitHub #512), which only Chrome has'),
    ('shadow-dom/focus-navigation/reading-flow/grid-rows.html', 'reading-flow over a grid (GitHub #512), which only Chrome has'),
    ('shadow-dom/focus-navigation/reading-flow/simplified-layout.html', 'reading-flow, which only Chrome has'),
    ('shadow-dom/wheel-event-related-target.html', 'no browser passes it: 0 of 1'),
    # The directories of css/ that joined in December 2026 (INCLUDE), of which no browser passes these: wpt.fyi's stable
    # runs of 2026-12-18 at 378208ebc4, Chrome 159, Firefox 162 and Safari 27.3.
    ('css/css-break/grid/grid-lanes/row-breaks-018.html', 'no browser passes it: 0 of 2'),
    ('css/css-display/display-contents-focusable-001.html', 'no browser passes it: 0 of 1 (Crane does: an element that delegates its rendering may have the focus, HTML 6.6.2)'),
    ('css/css-display/focus/display-contents-focus.html', 'no browser passes it: 0 of 5 (Crane does: an element that delegates its rendering may have the focus, HTML 6.6.2)'),
    ('css/css-overflow/scroll-markers/root-scroll-marker-activation-and-scroll-tracking.html', 'no browser passes it: 0 of 1'),
    ('css/css-overflow/scroll-markers/scroll-marker-next-focus.html', 'no browser passes it: 0 of 1'),
    ('css/css-position/sticky/position-sticky-input-box-gets-focused-after-scroll.html', 'no browser passes it: 0 of 1'),
    ('css/css-position/sticky/position-sticky-scrollIntoView.html', 'no browser passes it: 0 of 1'),
    ('css/css-position/sticky/sticky-after-input.html', 'no browser passes it: 0 of 1'),
    ('css/css-text/i18n/ja/css-text-line-break-ja-pr-normal.html', 'no browser passes it: 0 of 8'),
    ('css/css-text/i18n/ja/css-text-line-break-ja-pr-strict.html', 'no browser passes it: 0 of 8'),
    ('css/css-text/i18n/zh/css-text-line-break-zh-pr-normal.html', 'no browser passes it: 0 of 8'),
    ('css/css-text/i18n/zh/css-text-line-break-zh-pr-strict.html', 'no browser passes it: 0 of 8'),
    ('css/css-text/text-align/text-align-last-empty-inline.html', 'no browser passes it: 0 of 1'),
    ('css/css-text/text-fit/text-autospace.html', 'no browser passes it: 0 of 2'),
    ('css/css-values/viewport-units-scrollbars-root-properties-001.html', 'no browser passes it: 0 of 1'),
    ('css/cssom-view/cssom-geometryutils-connected-callback.html', 'no browser passes it: 0 of 2: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-convertPointFromNode.html', 'no browser passes it: 0 of 20: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-convertQuadFromNode.html', 'no browser passes it: 0 of 18: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-convertRectFromNode.html', 'no browser passes it: 0 of 18: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-cross-origin-path.https.html', 'no browser passes it: 0 of 1: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-fragmentation.html', 'no browser passes it: 0 of 4: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-getBoxQuads-options.html', 'no browser passes it: 0 of 17: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-lifecycle.html', 'no browser passes it: 0 of 4: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-same-origin-iframe.html', 'no browser passes it: 0 of 2: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-shadow-dom.html', 'no browser passes it: 0 of 2: GeometryUtils'),
    ('css/cssom-view/cssom-geometryutils-text.html', 'no browser passes it: 0 of 2: GeometryUtils'),
    ('css/cssom-view/cssom-getBoxQuads-001.html', 'no browser passes it: 0 of 6: GeometryUtils'),
    ('css/cssom-view/cssom-getBoxQuads-002.html', 'no browser passes it: 0 of 1: GeometryUtils'),
    ('css/cssom-view/scrollParent-quirks-mode.html', 'no browser passes it: 0 of 1: scrollParent()'),
    ('css/cssom-view/scrollParent-shadow-tree.html', 'no browser passes it: 0 of 4: scrollParent()'),
    ('css/cssom-view/scrollParent.html', 'no browser passes it: 0 of 12: scrollParent()'),
    ('css/mediaqueries/at-custom-media-cssom.html', 'no browser passes it: 0 of 10: the CSSOM of @custom-media'),
    ('css/css-text/wrap-inside/wrap-inside-computed.html', 'wrap-inside (CSS Text 4), which no browser ships'),
    ('css/css-grid/grid-definition/grid-auto-repeat-rows-dynamic-height-001.html', 'no browser passes it: 0 of 3'),
    # wpt.fyi's stable runs of 2026-12-25 at 2d7e1d078d: Safari 27.3 passes 2,488 of its 2,832 subtests, Chrome 159 and Firefox 162
    # those that are about something else.
    ('css/css-grid/grid-lanes/', 'grid lanes (CSS Grid 3, a working draft), which only Safari ships and the layout has not'),
    ('css/css-ui/accent-color-keyword-resolution.html', 'asks the pixels of a canvas'),
    # css/css-scroll-snap/ (GitHub #1656): wpt.fyi's stable runs of 2026-12-28 at 459f22f9df, Chrome 159 and Safari 27.3, and of 2026-12-18 at 378208ebc4, Firefox 162.
    ('css/css-scroll-snap/capturing-snap-positions.html', 'no browser passes it: 0 of 1'),
    ('css/css-scroll-snap/single-axis-001.html', 'no browser passes it: 0 of 2: a box that scrolls on one axis alone, by `overflow: auto clip`'),
    ('css/css-scroll-snap/single-axis-003.html', 'no browser passes it: 0 of 1: a box that scrolls on one axis alone, by `overflow: auto clip`'),
    ('css/css-scroll-snap/single-axis-004.html', 'no browser passes it: 0 of 2: a box that scrolls on one axis alone, by `overflow: auto clip`'),
    ('css/css-scroll-snap/single-axis-005.html', 'no browser passes it: 0 of 2: a box that scrolls on one axis alone, by `overflow: auto clip`'),
    ('css/css-scroll-snap/single-axis-006.html', 'no browser passes it: 0 of 2: a box that scrolls on one axis alone, by `overflow: auto clip`'),
    ('css/css-scroll-snap/single-axis-007.html', 'no browser passes it: 0 of 1: a box that scrolls on one axis alone, by `overflow: auto clip`'),
    ('css/css-scroll-snap/single-axis-008.html', 'no browser passes it: 0 of 2: a box that scrolls on one axis alone, by `overflow: auto clip`'),
    ('css/css-scroll-snap/single-axis-009.html', 'no browser passes it: 0 of 1: a box that scrolls on one axis alone, by `overflow: auto clip`'),
    ('css/css-scroll-snap/snap-events/', 'scrollsnapchange and scrollsnapchanging (CSS Scroll Snap 2, a draft), which only Chrome has'),
    ('css/css-scroll-snap/scroll-snap-type-pair-005.html', 'scrollsnapchange (CSS Scroll Snap 2, a draft), which only Chrome has'),
    ('css/css-scroll-snap/snap-to-column-scroll-origin.html', 'snaps to ::column (CSS Multi-column Layout 2, a draft), which only Chrome has'),
    ('css/css-scroll-snap/snap-after-style-change-respects-scroll-behavior.html', 'a snap that is a smooth scroll, which only Chrome has'),
    ('css/css-scroll-snap/overflowing-snap-areas-nested.html', 'the scrollport keeps clear of an area within one that covers it, in Chrome alone: CSS Scroll Snap 1 5.2.2 has it rest there, and so have Firefox and Safari'),
    ('css/css-scroll-snap/scroll-snap-nested-snap-area-layout-changed.html', 'as overflowing-snap-areas-nested.html: Chrome alone'),
    ('css/css-scroll-snap/scroll-snap-stop-002-nested.html', 'as overflowing-snap-areas-nested.html: Chrome alone'),
    # scroll-animations/ (GitHub #1657): wpt.fyi's stable runs of 2026-12-28, Chrome 159, Firefox 162 and Safari 27.3.
    ('scroll-animations/animation-trigger/', 'animation triggers (Animation Triggers 1, a draft), which only Chrome has'),
    ('scroll-animations/css/scroll-timeline-multi-pass.tentative.html', 'no browser passes it: 0 of 1'),
    ('scroll-animations/css/scroll-timeline-on-pseudo-like-part.html', 'a timeline whose source is a pseudo-element that is like a part: Chrome alone'),
    ('scroll-animations/css/scroll-timeline-with-percent-delay.tentative.html', 'a delay in percent, which only Chrome has: CSS Animations and Web Animations 2 have no such delay'),
    ('scroll-animations/css/view-timeline-with-delay-and-range.tentative.html', 'a delay in percent, which only Chrome has: CSS Animations and Web Animations 2 have no such delay'),
    ('scroll-animations/view-timelines/zero-intrinsic-iteration-duration.tentative.html', 'a delay in percent, which only Chrome has: CSS Animations and Web Animations 2 have no such delay'),
    ('scroll-animations/css/timeline-names-ident-function.html', 'ident() (CSS Values 5, a draft), which only Safari has'),
    ('scroll-animations/scroll-timelines/scroll-timeline-source-single-axis-outer.html', 'a box that scrolls on one axis alone, by `overflow: auto clip`: Chrome alone'),
    ('scroll-animations/scroll-timelines/scroll-timeline-source-single-axis-progress.html', 'a box that scrolls on one axis alone, by `overflow: auto clip`: Chrome alone'),
    ('scroll-animations/scroll-timelines/scroll-timeline-source-single-axis-viewport-writing-mode.html', 'no browser passes it: 0 of 1'),
    ('scroll-animations/view-timelines/view-timeline-source-single-axis-outer.html', 'a box that scrolls on one axis alone, by `overflow: auto clip`: Chrome alone'),
    ('scroll-animations/view-timelines/view-timeline-get-current-time-range-name.tentative.html', 'no browser passes it: 0 of 1: getCurrentTime() of a range'),
    ('scroll-animations/view-timelines/block-view-timeline-current-time-vertical-rl.tentative.html', 'the scroll positions of a vertical writing mode: Chrome alone passes it, and the layout has them not'),
    ('scroll-animations/view-timelines/sticky/view-timeline-sticky-containing-block-clamp.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/sticky/view-timeline-sticky-offscreen-1.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/sticky/view-timeline-sticky-offscreen-2.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/sticky/view-timeline-sticky-offscreen-3.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/sticky/view-timeline-sticky-offscreen-4.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/sticky/view-timeline-sticky-offscreen-5.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/sticky/view-timeline-sticky-offscreen-6.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/sticky/view-timeline-sticky-offscreen-7.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/view-timeline-sticky-block.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/view-timeline-sticky-inline.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/view-timelines/view-timeline-sticky-subpixel-adjustment.html', 'where a box that sticks comes into view and leaves it, for which the layout has no answer yet'),
    ('scroll-animations/css/view-timeline-animation.html', 'has what ends at the end of its timeline active there, by an older text of Web Animations 2, 2.4.4; the text of now goes by where the scrolling ends, and so do Chrome, Crane (docs/deviations.md) and view-timelines/block-view-timeline-current-time.tentative.html'),
    # A choice of Crane's: its scroll bars take no room, as those of a phone and of macOS.
    ('css/css-overflow/scrollbar-gutter-propagation-001.html', 'a scroll bar that takes room, and Crane\'s take none'),
    ('css/css-overflow/scrollbar-gutter-propagation-002.html', 'a scroll bar that takes room, and Crane\'s take none'),
    ('css/css-overflow/scrollbar-gutter-propagation-003.html', 'a scroll bar that takes room, and Crane\'s take none'),
    ('css/css-overflow/scrollbar-gutter-propagation-007.html', 'a scroll bar that takes room, and Crane\'s take none'),
    ('css/css-values/viewport-units-scrollbars-compute.html', 'a scroll bar that takes room, and Crane\'s take none'),
]


# Every other top folder of the web tests: left out whole, each with why. Together with INCLUDE and crane/ it names them all, so that a folder
# which an update of the web tests brings is looked at once: main() ends for one that is named nowhere, and so does a test of
# tests/wpt_runner/config.zig for a checked-out tree. import-maps/ was in no list and in no figure until somebody met it by chance (GitHub #1517).
OUT_FOLDERS = {
    # In a standard, passed by at least one browser, and nothing is missing but the work: they come in with 0.3.
    'acid': "Acid3's numbered tests of DOM, HTML and CSS",
    'apng': 'PNG 3: whether a <source> of type image/apng is taken',
    'audio-session': 'navigator.audioSession; Safari alone',
    'autoplay-policy-detection': 'navigator.getAutoplayPolicy(); Firefox alone',
    'badging': 'navigator.setAppBadge()',
    'close-watcher': 'HTML: close requests and CloseWatcher',
    'compat': 'the Compatibility standard: -webkit- names, window.event, the root scroller',
    'contenteditable': 'HTML: contenteditable="plaintext-only", designMode',
    'cssom': 'CSSOM: two crashtests, no others',
    'density-size-correction': "HTML: a picture's size by its EXIF resolution",
    'device-bound-session-credentials': 'a session bound to a key of the device; Chrome alone',
    'encoding-detection': 'HTML: the encoding of a page that says none; 70 of the 75 files are tentative',
    'fedcm': 'Federated Credential Management; Chrome alone',
    'focus': 'HTML: the focus across frames',
    'fs': "the File System standard: the origin's own file system",
    'imagebitmap-renderingcontext': "HTML: a canvas's bitmaprenderer context",
    'inert': 'HTML: the attribute inert',
    'input-events': 'beforeinput and input as a page is edited',
    'js': 'ECMAScript as a page has it',
    'largest-contentful-paint': 'Largest Contentful Paint',
    'loading': 'HTML: loading="lazy" of pictures and frames',
    'media-capabilities': 'navigator.mediaCapabilities',
    'mediasession': 'navigator.mediaSession',
    'network-error-logging': 'Network Error Logging; Chrome alone',
    'notifications': 'the Notifications standard',
    'old-tests': 'HTML, DOM and the selection: older tests that all three pass',
    'paint-timing': 'Paint Timing',
    'permissions-policy': 'Permissions Policy; Chrome has most of it',
    'png': "PNG 3: a picture's chunks",
    'pointerevents': 'Pointer Events',
    'preload': 'HTML and Fetch: preload, modulepreload, Early Hints',
    'print': 'HTML: a page that is printed; one crashtest',
    'push-api': 'the Push API, which needs a push service for most',
    'reporting': 'the Reporting API',
    'requestidlecallback': 'requestIdleCallback(); Chrome and Firefox',
    'screen-wake-lock': 'the Screen Wake Lock API',
    'secure-contexts': 'Secure Contexts',
    'server-timing': 'Server Timing',
    'speculation-rules': 'HTML: speculation rules; Chrome, and Safari in part',
    'timing-entrytypes-registry': 'PerformanceObserver.supportedEntryTypes',
    'touch-events': 'Touch Events, on a computer without the four handlers (#145)',
    'visual-viewport': 'CSSOM View: window.visualViewport',
    'webdriver': 'navigator.webdriver; one file',
    'xml': 'XML and XSLT in a page; 11 crashtests',
    # The same, and the work of a later version.
    'speech-api': '0.5: the Web Speech API',
    'webaudio': '0.5: Web Audio (#41)',
    'webgl': '0.5: WebGL',
    'webmcp': '0.5: WebMCP (#55)',
    'webrtc': '0.5: WebRTC',
    'webrtc-encoded-transform': '0.5: WebRTC',
    'webrtc-extensions': '0.5: WebRTC',
    'webrtc-ice': '0.5: WebRTC',
    'webrtc-identity': '0.5: WebRTC',
    'webrtc-priority': '0.5: WebRTC',
    'webrtc-stats': '0.5: WebRTC',
    'webrtc-svc': '0.5: WebRTC',
    'webtransport': '0.5: WebTransport',
    'worklets': "0.5: the worklets come with Web Audio; the paint and the layout worklet are nobody's",
    # All three browsers have them, and no working group has published the standard yet: the user's word.
    'entries-api': 'webkitGetAsEntry(), webkitdirectory',
    'media-playback-quality': 'getVideoPlaybackQuality(); one file',
    'scroll-to-text-fragment': 'text fragments: #:~:text=',
    'storage-access-api': 'document.requestStorageAccess()',
    'video-rvfc': 'requestVideoFrameCallback(), of a playing video',
    # Need a decoder, an encoder or a playing video.
    'encrypted-media': 'a content decryption module',
    'jpegxl': 'a decoder of JPEG XL',
    'media-source': 'Media Source Extensions: decoders',
    'mediacapture-fromelement': 'the pictures and the sound of a playing element',
    'mediacapture-record': 'encoders',
    'picture-in-picture': 'the frames of a playing video',
    'webcodecs': 'encoders and decoders',
    # Need a device, or an app of the system that shows itself.
    'accelerometer': 'a motion sensor',
    'ambient-light': 'a light sensor',
    'audio-output': 'loudspeakers, and a prompt that chooses one',
    'battery-status': 'a battery; Chrome alone',
    'bluetooth': 'Bluetooth',
    'compute-pressure': "the processor's load; Chrome alone",
    'contacts': "a phone's contacts",
    'device-posture': 'a folding screen; Chrome alone',
    'digital-credentials': 'a wallet of the system',
    'gamepad': 'a gamepad',
    'generic-sensor': 'sensors',
    'gyroscope': 'a gyroscope',
    'html-media-capture': "a phone's camera: the attribute capture",
    'magnetometer': 'a magnetometer',
    'mediacapture-extensions': 'a camera and a microphone',
    'mediacapture-handle': 'a captured tab',
    'mediacapture-image': 'a camera',
    'mediacapture-insertable-streams': 'a camera',
    'mediacapture-region': 'a captured tab',
    'mediacapture-streams': 'a camera and a microphone',
    'mst-content-hint': 'the tracks of a camera',
    'orientation-event': 'a motion sensor',
    'orientation-sensor': 'a motion sensor',
    'payment-method-id': 'an app that pays',
    'payment-method-manifest': 'an app that pays',
    'payment-request': 'an app that pays',
    'presentation-api': 'a second screen; Chrome alone',
    'proximity': 'a proximity sensor',
    'remote-playback': 'a television',
    'screen-capture': 'a screen to capture',
    'secure-payment-confirmation': 'an app that pays; Chrome alone',
    'serial': 'a serial port',
    'vibration': "a phone's vibration",
    'viewport': 'a folding screen',
    'viewport-segments': 'a folding screen',
    'virtual-keyboard': "a phone's keyboard",
    'web-based-payment-handler': 'an app that pays',
    'web-nfc': "a phone's NFC",
    'web-otp': "a phone's text messages",
    'web-share': "the system's share sheet",
    'webhid': 'devices of the system',
    'webmidi': 'an instrument',
    'webnn': "a neural network's processor; Chrome alone",
    'webusb': 'devices of the system',
    'webxr': 'a headset',
    # In a community group's draft, or in one that was never published.
    'ai': 'a language model of the browser (Prompt, Summarizer, Translator)',
    'background-fetch': 'Background Fetch; Chrome alone',
    'background-sync': 'Background Sync; Chrome alone',
    'captured-mouse-events': 'the mouse of a captured screen',
    'client-hints': 'which client hints a request has; Chrome alone',
    'content-index': 'Content Index',
    'cpu-performance': 'navigator.cpuPerformance; Chrome alone',
    'delegated-ink': 'the Ink API; Chrome alone',
    'deprecation-reporting': 'reports of deprecated features',
    'device-memory': 'navigator.deviceMemory; Chrome alone',
    'direct-sockets': 'sockets of an isolated app',
    'document-picture-in-picture': 'Document Picture-in-Picture; Chrome and Firefox',
    'document-policy': 'Document Policy',
    'element-timing': 'Element Timing; Chrome alone',
    'eyedropper': 'EyeDropper; Chrome alone',
    'fenced-frame': 'fenced frames, which Chrome has given up',
    'file-system-access': 'showOpenFilePicker() and its kin; Chrome alone',
    'font-access': 'queryLocalFonts(); Chrome alone',
    'idle-detection': 'IdleDetector; Chrome alone',
    'input-device-capabilities': 'InputDeviceCapabilities; Chrome alone',
    'installedapp': 'getInstalledRelatedApps(); Chrome alone',
    'intervention-reporting': "reports of the browser's interventions",
    'is-input-pending': 'scheduling.isInputPending(); Chrome alone',
    'js-self-profiling': 'Profiler; Chrome alone',
    'keyboard-lock': 'keyboard.lock(); Chrome alone',
    'keyboard-map': 'keyboard.getLayoutMap(); Chrome alone',
    'layout-instability': 'Layout Instability; Chrome alone',
    'managed': "navigator.managed; a company's policy",
    'measure-memory': 'performance.measureUserAgentSpecificMemory(); Chrome alone',
    'nav-tracking-mitigations': 'bounce tracking; Chrome alone',
    'netinfo': 'navigator.connection; Chrome alone',
    'page-lifecycle': 'freeze and resume; Chrome alone',
    'periodic-background-sync': 'Periodic Background Sync; Chrome alone',
    'private-click-measurement': 'Private Click Measurement; Safari alone',
    'savedata': 'navigator.connection.saveData; Chrome alone',
    'ua-client-hints': 'navigator.userAgentData; Chrome alone',
    'web-extensions': 'extensions of the browser',
    # Every file is tentative, so the exclusions above have them already.
    'connection-allowlist': 'Connection Allowlists',
    'container-timing': 'Container Timing',
    'hsts': 'HSTS in the frames of another site',
    'https-upgrades': 'HTTPS upgrades',
    'scroll-performance-timing': 'Scroll Performance Timing',
    'signed-exchange': 'signed exchanges',
    'soft-navigation-heuristics': 'soft navigations',
    'subapps': 'apps of an app',
    'trust-tokens': 'Private State Tokens',
    'web-bundle': 'web bundles',
    'web-install': 'the <install> element',
    'web-monetization': 'Web Monetization',
    'window-management': 'a second screen',
    # No browser has them.
    'animation-worklet': 'CSS Animation Worklet',
    'permissions-request': 'permissions.request()',
    'permissions-revoke': 'permissions.revoke()',
    'shape-detection': 'Shape Detection',
    # Withdrawn, or renamed.
    'content-dpr': 'the Content-DPR header; Chrome alone',
    'geolocation-sensor': 'GeolocationSensor',
    'merchant-validation': 'MerchantValidationEvent',
    'payment-method-basic-card': 'the payment method basic-card',
    'screen-details': 'the former name of window-management/',
    # The web tests' own harness.
    'infrastructure': "the web tests' own harness",
    # No test of a kind that the runner runs.
    'annotation-model': 'manual tests alone',
    'annotation-protocol': 'manual tests alone',
    'annotation-vocab': 'manual tests alone',
    'appmanifest': 'manual tests alone',
    'aria': "tests of the accessibility tree's API, another kind",
    'avif': 'reftests of the decoder alone',
    'common': 'what other tests load',
    'conformance-checkers': 'pages for validators',
    'docs': 'the documentation',
    'dpub-aria': 'manual tests alone',
    'fonts': 'fonts that other tests load',
    'gif': 'a reftest of the decoder alone',
    'graphics-aam': 'manual tests alone',
    'html-longdesc': 'manual tests alone',
    'html-ruby-extensions': 'reftests alone',
    'images': 'pictures that other tests load',
    'interfaces': 'the IDL that idlharness reads',
    'mathml-aam': "tests of the accessibility tree's API, another kind",
    'media': 'media that other tests load',
    'resources': 'the harness',
    'third_party': 'test262 and libraries',
    'tools': 'the server and the tools',
    'webgpu': 'its tests are a suite of their own, which is built (0.5)',
}


def walk(node, prefix=()):
    """Yield (path, url_count) for every testharness entry in the manifest."""
    for key, value in node.items():
        path = prefix + (key,)
        if isinstance(value, dict):
            yield from walk(value, path)
        elif isinstance(value, list):
            # [hash, [url, extras], [url, extras], ...]: the first element is
            # the file's hash, not a URL.
            yield '/'.join(path), len(value) - 1


# Files a directory exclusion leaves out that are in by name, each with the one
# exclusion it is exempt from (lane a11y1, the integrator 2026-11-24).
EXCLUSION_EXCEPTIONS = {
    'html/semantics/popovers/popover-minimum-role.html': 'html/semantics/popovers/',
    # The key formats raw-secret and raw-public for the algorithms of the Web Cryptography specification itself (#728):
    # Chrome and Firefox pass it whole.
    'WebCryptoAPI/modern-algos/import_export/raw_format_aliases.https.any.js': 'WebCryptoAPI/modern-algos/',
    # measureText() and the letters' and the words' spacing in it (#1442). The others of html/canvas/ read pixels, or a font file of the page's (#1448).
    **{f'html/canvas/{canvas}/text/2d.text.{name}.{kind}': '/canvas/'
       for canvas, kinds in (('element', ('html',)), ('offscreen', ('html', 'worker.js')))
       for kind in kinds
       for name in ('drawing.style.letterSpacing.change.font', 'drawing.style.letterSpacing.measure', 'drawing.style.measure.direction',
                    'drawing.style.measure.rtl.text', 'drawing.style.measure.textAlign', 'drawing.style.wordSpacing.change.font',
                    'drawing.style.wordSpacing.measure', 'measure.fontBoundingBox.ahem', 'measure.width.empty', 'measure.width.nullCharacter')},
    # The tracks of a grid beside those of grid lanes, which are out: every browser passes it.
    'css/css-grid/grid-lanes/grid-lanes-grid-template-columns-computed-withcontent.html': 'css/css-grid/grid-lanes/',
}


def excluded(path):
    for pattern, _ in EXCLUDE:
        if pattern in path or path.startswith(pattern.lstrip('/')):
            if EXCLUSION_EXCEPTIONS.get(path) == pattern:
                continue
            # Explicitly reviewed tentative files do not waive any other
            # exclusion (geometry, unsupported formats, hardware, etc.).
            if pattern in ('/tentative/', '.tentative.') and any(
                    path == prefix for prefix, _ in INCLUDE):
                continue
            return True
    return False


# Additional prefixes included only for `--crashtests` (lane crashtest1 / infra-ci1):
# a11y testharness lives under accname/, html-aam/, wai-aria/, core-aam/, etc.,
# while WPT places accessibility crashtests under top-level accessibility/crashtests/.
CRASHTEST_INCLUDE_EXTRA = [
    ('accessibility/crashtests/', 'accessibility tree crashtests (outside testharness INCLUDE)'),
]

# Crashtests the worklist leaves out beyond the testharness exclusions: none (lane gate2,
# 2026-11-27, audit reports I M1 and F M3). Lanes crashtest1 (36c0adab7) and crashfix1
# (163e2fb2b) left out the 10 that timed out, and 53396ada9 an 11th, instead of letting the gate
# judge them: a crashtest that does not finish blocks like any other file, and one that fails
# only for a reason the gate exempts (needs-renderer, needs-decoder, follows-majority) is listed
# in tools/wpt_gate_exemptions.txt with its evidence, like every other file - never dropped
# from the list. Back in: dom/nodes/crashtests/multiple-append-mutated-in-unload.https.html,
# service-workers/cache-storage/crashtests/cache-response-clone.https.html,
# accessibility/crashtests/content-visibility-generated-content-removal.html,
# css/selectors/crashtests/chrome-bug-565742178.html,
# dom/nodes/moveBefore/moveBefore-range-iframe-crash.html,
# editing/crashtests/designMode-caret-change.html,
# editing/crashtests/inserthorizontalrule-in-textarea-in-editor-and-undo-on-error-events.html,
# editing/crashtests/insertimage-with-replacing-selection-in-picture-element.html,
# resize-observer/multiple-observers-with-mutation-crash.html,
# selection/crashtests/selectall-and-find-svg-text-on-selectstart.html,
# html/semantics/embedded-content/the-audio-element/audio-with-replaced-after-pseudo-crash.html.
CRASHTEST_EXCLUDE = []


# --- Crane's own tests (GH #240, the integrator's rulings cwl1-1, 2026-12-09). ---
# tests/wpt/crane/ is Crane's, not upstream WPT, so the scope tables above (INCLUDE,
# EXCLUDE) do not apply to it, and MANIFEST.json - regenerated only at a WPT update -
# does not know its newer files. A file under crane/ is in the worklist when WPT's own
# manifest code makes it a testharness test or a crashtest: tools/manifest/sourcefile.py
# SourceFile.manifest_items, the step `wpt manifest` runs for every file, run here on
# each COMMITTED file (the WPT submodule's HEAD, read with git) so that a lane's
# uncommitted test or probe in the checkout never enters the worklist. So a helper page
# (a popup or an iframe with no testharness.js, a resources/ or support/ file, a
# .headers file) stays out by WPT's rule, not by a list; a helper that loads
# testharness.js belongs in crane/resources/, where WPT puts such pages.
# tests/wpt_runner/config.zig holds the worklist to the same rule (its Crane worklist
# tests, through manifest.zig's port of the classification).
CRANE_DIR = 'crane/'
# Files WPT's rule makes tests that are not tests of Crane; config.zig
# crane_test_exclusions says the same.
CRANE_EXCLUDE = [
    ('crane/harness-overhead/',
     '200 copies of an empty test that measure what a runner costs per file, run on their '
     'own in Crane and a browser by the reference run (its README: never in the worklist)'),
]


def crane_tests(wpt_root):
    """{path: (manifest item type, test URL count)} for every committed file under crane/
    that WPT's manifest code makes a testharness test or a crashtest, outside CRANE_EXCLUDE."""
    tools = os.path.join(wpt_root, 'tools')
    if not os.path.exists(os.path.join(tools, 'manifest', 'sourcefile.py')):
        sys.exit(f"WPT's manifest code not found under {tools}: the tests/wpt submodule may not be checked out.")
    sys.path.insert(0, tools)
    import localpaths  # noqa: F401 - puts WPT's third_party (html5lib, ...) on sys.path
    from manifest.sourcefile import SourceFile

    def git(*args, **kw):
        return subprocess.run(['git', '-C', wpt_root] + list(args), check=True, capture_output=True, **kw).stdout

    head = git('rev-parse', 'HEAD', text=True).strip()
    paths = [p for p in git('ls-tree', '-r', '-z', '--name-only', 'HEAD', '--', CRANE_DIR).decode().split('\0') if p]
    # Each file's committed bytes, in one git process.
    batch = git('cat-file', '--batch', input=''.join(f'HEAD:{p}\n' for p in paths).encode())
    out = {}
    at = 0
    for path in paths:
        eol = batch.index(b'\n', at)
        header = batch[at:eol].split()
        size = int(header[2])
        contents = batch[eol + 1:eol + 1 + size]
        at = eol + 1 + size + 1
        if any(path.startswith(prefix) for prefix, _ in CRANE_EXCLUDE):
            continue
        kind, items = SourceFile(wpt_root, path, '/', contents=contents).manifest_items()
        if kind in ('testharness', 'crashtest'):
            out[path] = (kind, len(items))
    return head, len(paths), out


def crashtest_excluded(path):
    if excluded(path):
        return True
    for pattern, _ in CRASHTEST_EXCLUDE:
        if path == pattern:
            return True
    return False


def choose(manifest_items, kind):
    """The worklist's sources of one manifest item kind, each with the prefix
    that took it in: (chosen, sources per prefix, urls per prefix, corpus size)."""
    items = list(walk(manifest_items.get(kind, {})))
    include_table = (INCLUDE + CRASHTEST_INCLUDE_EXTRA) if kind == 'crashtest' else INCLUDE
    is_excluded = crashtest_excluded if kind == 'crashtest' else excluded
    chosen = {}
    sources = collections.Counter()
    urls = collections.Counter()
    for path, url_count in items:
        if is_excluded(path):
            continue
        for prefix, why in include_table:
            if path.startswith(prefix):
                chosen[path] = url_count
                sources[prefix] += 1
                urls[prefix] += url_count
                break
    return chosen, sources, urls, len(items)


def check_folders(manifest_items):
    """End the script unless each top folder with a test that the runner runs is in INCLUDE or in OUT_FOLDERS, and none in both."""
    folders = {path.split('/')[0] for kind in ('testharness', 'crashtest')
               for path, _ in walk(manifest_items.get(kind, {})) if '/' in path}
    included = {prefix.split('/')[0] for prefix, _ in INCLUDE + CRASHTEST_INCLUDE_EXTRA} | {CRANE_DIR.rstrip('/')}
    there = {path.split('/')[0] for kind in manifest_items for path in manifest_items[kind]}
    for folders_of, what in (
            (folders - included - set(OUT_FOLDERS), 'named nowhere: give each a row of INCLUDE or of OUT_FOLDERS, with the reason'),
            (included & set(OUT_FOLDERS), 'in INCLUDE and in OUT_FOLDERS'),
            (set(OUT_FOLDERS) - there, 'in OUT_FOLDERS and no longer in the web tests')):
        if folders_of:
            sys.exit(f"{len(folders_of)} folders of the web tests are {what}: {', '.join(sorted(folders_of))}")


def main():
    # Both default to this checkout. --manifest lets the worklist be generated
    # against a WPT tree that is not tests/wpt yet (a rebuilt snapshot before
    # its cut-over); --worklist and --crashtest-index write somewhere other
    # than the checked-in files.
    #
    # ONE worklist (lane gate2, the integrator's approval 2026-11-27 5:18 PM ET):
    # the testharness files AND the crashtests (MANIFEST.json items.crashtest),
    # so every reader of the worklist - the generation sweep, wpt_ab --full,
    # the bug-finding run and wpt_build_compare, tools/wpt_progress.py and the
    # site - runs and counts the crashtests too, with no second list to drift
    # (generations 238 and 240 swept none). The runner runs each path by its
    # manifest type (manifest.zig isCrashtest). tests/wpt_0_1_crashtests.txt
    # is written beside it as the worklist's crashtest INDEX: which of its
    # files the gate judges by the crashtest rule (tools/wpt_progress.py
    # gate_status), never a list anything runs from.
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--manifest', default=MANIFEST,
                        help='MANIFEST.json to read (default: tests/wpt/MANIFEST.json)')
    parser.add_argument('--worklist', default=WORKLIST,
                        help='worklist to write (default: tests/wpt_0_1_worklist.txt)')
    parser.add_argument('--crashtest-index', default=CRASHTEST_WORKLIST,
                        help="the worklist's crashtests to write (default: tests/wpt_0_1_crashtests.txt)")
    parser.add_argument('--wpt-root', default=None,
                        help="the WPT checkout whose committed crane/ is read (default: the manifest's directory)")
    args = parser.parse_args()
    manifest = args.manifest

    if not os.path.exists(manifest):
        sys.exit(f"manifest not found: {manifest}\n"
                 "The tests/wpt submodule may not be checked out.")

    manifest_items = json.load(open(manifest))['items']
    check_folders(manifest_items)
    harness, h_sources, h_urls, h_corpus = choose(manifest_items, 'testharness')
    crash, c_sources, c_urls, c_corpus = choose(manifest_items, 'crashtest')
    # Crane's own tests: from the committed tree, never from the manifest's copy of crane/.
    for table in (harness, crash):
        for path in [p for p in table if p.startswith(CRANE_DIR)]:
            del table[path]
    wpt_root = args.wpt_root or os.path.dirname(os.path.abspath(manifest))
    crane_head, crane_files, crane = crane_tests(wpt_root)
    crane_by_kind = collections.Counter()
    for path, (kind, n_urls) in crane.items():
        (harness if kind == 'testharness' else crash)[path] = n_urls
        crane_by_kind[kind] += 1
    both = set(harness) & set(crash)
    if both:
        sys.exit(f"a path is both a testharness test and a crashtest in the manifest: {sorted(both)[:5]}")
    chosen = dict(harness)
    chosen.update(crash)
    n_urls = sum(chosen.values())

    with open(args.worklist, 'w') as f:
        f.write("# Crane 0.1 WPT worklist - GENERATED by tools/wpt_subset.py\n")
        f.write("# Do not hand-edit. Change the INCLUDE/EXCLUDE tables in that\n")
        f.write("# script, which carry the reason for every decision, and re-run it.\n")
        # No counts: each change that adds a test would change that line, and any two of them
        # would conflict in it (GitHub #2178). They are printed below.
        for path in sorted(chosen):
            f.write(path + '\n')

    with open(args.crashtest_index, 'w') as f:
        f.write("# The crashtests of tests/wpt_0_1_worklist.txt - GENERATED by tools/wpt_subset.py\n")
        f.write("# Do not hand-edit, and do not run from it: the worklist holds these files too.\n")
        f.write("# It is the gate's index of which worklist files are crashtests (MANIFEST.json\n")
        f.write("# items.crashtest), judged by the crashtest rule (tools/wpt_progress.py gate_status).\n")
        f.write(f"# {len(crash)} sources, {sum(crash.values())} test URLs\n")
        for path in sorted(crash):
            f.write(path + '\n')

    print(f"{len(chosen)} sources, {n_urls} test URLs: {len(harness)} testharness "
          f"(corpus {h_corpus}), {len(crash)} crashtests (corpus {c_corpus})\n")
    for title, sources, urls, table in (('testharness', h_sources, h_urls, INCLUDE),
                                        ('crashtest', c_sources, c_urls, INCLUDE + CRASHTEST_INCLUDE_EXTRA)):
        print(f"{title}:")
        print(f"{'sources':>8} {'urls':>7}  area")
        print('-' * 76)
        for prefix, why in table:
            if sources[prefix]:
                print(f"{sources[prefix]:8d} {urls[prefix]:7d}  {prefix:<50} {why}")
        print()
    print(f"crane (Crane's own tests, the WPT fork at {crane_head[:10]}): {len(crane)} of {crane_files} "
          f"committed files under crane/ ({crane_by_kind['testharness']} testharness, "
          f"{crane_by_kind['crashtest']} crashtests; {sum(n for _, n in crane.values())} test URLs)\n")
    print(f"written: {os.path.relpath(args.worklist, REPO)}, {os.path.relpath(args.crashtest_index, REPO)}")


if __name__ == '__main__':
    main()
