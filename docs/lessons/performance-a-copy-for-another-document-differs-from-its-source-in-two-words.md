# Performance: a copy for another document differs from its source in two words

**Date**: 2026-12-22
**Lesson**: When a short path has a condition that reads "the same document", ask what the other document would change in the result. For a copied node it is its node document and its registry's place: the condition kept every template on the long way for two words.

**Why**: A guard is written for the case at hand, and "same as" is the easy one to be sure of. It then stands for everything a different document might mean, and nobody lists what that is. Here the case it shut out is the one that pages have most: a template's contents live in an inert document of their own, so a library that keeps its markup in templates clones across documents for every use.

**What Happened**: Lane ins653 (GitHub #758). A clone's copies had been made from their sources for some weeks - the name record, the attribute list and the data are shared, no tag name is looked up - "where the source is in the document the copy is for". `importNode(template.content, true)`, and the adoption after `template.content.cloneNode(true)`, still created each element by its name and adopted each node by itself. Everything the copy shares belongs to the Browser and says nothing of a document. What does: the word that names the document with its generation, and where the element keeps its registry (DOM "clone a single node" steps 2.1 to 2.3). One more fact came to light in the list: a document remembers whether any of its elements has a heading offset, for the attribute comes along in the shared list.

**Fix**: List what the copy has of the document, field by field, from the code that makes a new node. Give the destination those, worked out once a clone, and let the guard ask only that all the sources are in one document. A Debug build reads each copy back - node document, registry - and compares it with the standard's steps run in full.

**Takeaway**: **Before a guard says "the same X", write down the fields that X decides. If there are two of them, set two fields.**
