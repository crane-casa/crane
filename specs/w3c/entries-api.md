![logo](logo-folder.svg)

## 1. Goals

This specification documents the types and operations made available by
web browsers to script when a hierarchy of files and directories are
dragged and dropped onto a page or selected using form elements, or
equivalent user actions.

This is heavily based upon earlier drafts of
[\[file-system-api\]](#biblio-file-system-api "File API: Directories and System")
which defines similar types in the context of a sandboxed file system,
including operations for creating and modifying files and directories,
but which has not been broadly adopted by web browsers.

[note:] The APIs described by this document was initially
implemented in Google Chrome. Other browsers (at this time: Edge,
Firefox and Safari) are starting to support subsets of Chrome's APIs and
behavior. The intent of this document is to specify the common subset to
ensure that the implementations are interoperable.

## 2. Concepts

### 2.1. Names and Paths

A [name] is a string
which:

- does not contain \'/\' (U+002F SOLIDUS)

- does not contain NUL (U+0000)

- does not contain \'\\\' (U+005C REVERSE SOLIDUS)

- is not \'.\' (U+002E FULL STOP)

- is not \'..\' (U+002E FULL STOP, U+002E FULL STOP)

A [path segment] is a [name](#name), \'.\'
(U+002E FULL STOP) or \'..\' (U+002E FULL STOP, U+002E FULL STOP).

A [relative path] is a string consisting of one or more [path
segments](#path-segment) joined
by \'/\' (U+002F SOLIDUS) that does not start with \'/\' (U+002F
SOLIDUS).

An [absolute path] is a string consisting of \'/\' (U+002F SOLIDUS) followed
by zero or more [path segments](#path-segment) joined by \'/\' (U+002F SOLIDUS).

A [path] is either a
[relative path](#relative-path)
or an [absolute path](#absolute-path).

A [valid path]
is a
[`USVString`](https://webidl.spec.whatwg.org/#idl-USVString) which is a [path](#path).

### 2.2. Files and Directories

A [file] consists of
binary data and a [name] (a non-empty [name](#name)).

A [directory]
consists of a [name] (a
[name](#name)) and an ordered list of
members. Each member is either a [file](#file) or a [directory](#directory). Each member of a
[directory](#directory) must have a
distinct non-empty [name](#name).

A [root directory] is a [directory](#directory) that is not a member of a
[directory](#directory). A [root
directory](#root-directory)'s
[name](#name) is empty.

The [parent] of a
[file](#file) or
[directory](#directory) is the
[directory](#directory) it is a
member of. A [root directory](#root-directory) has no [parent](#parent).

EDITORIAL: Should
[directory](#directory) be defined
as a special type of [file](#file) so
that minimal changes are necessary in
[\[HTML\]](#biblio-html "HTML Standard")?

[note:] In most cases, the files and directories selected by
the user will be presented by the API as if contained by a *virtual
root* that does not exist as an entity in the actual native file system
backing the interaction with the API.

A [file system] consists of a [name] and a
[root] which is an associated [root
directory](#root-directory).
The [name](#file-system-name)
of a [file system](#file-system)
is a
[`USVString`](https://webidl.spec.whatwg.org/#idl-USVString) which is implementation defined but is unique to the
[file system](#file-system). A
[root directory](#root-directory) is associated with exactly one [file
system](#file-system).

[note:] Implementations could produce a
[name](#file-system-name) by
generating a UUID for each [file
system](#file-system) instance
with some fixed prefix and suffix strings applied. Authors using the API
are adviised not to make assumptions about the structure or content of
the names.

### 2.3. Entries

An [entry]
is either a [file entry] or a [directory entry].

An [entry](#entry-concept) has
an [name] (a [name](#name)) and a
[full path] (an
[absolute path](#absolute-path)).

An [entry](#entry-concept) also
has a [root], which is an associated [root
directory](#root-directory).

[note:] [Entries](#entry-concept) are defined in terms of [paths](#path) relative to a [root
directory](#root-directory) to
account for the fact that a native file system backing the interaction
with the API could be modified asynchronously during operations such as
enumerating the contents of a directory. Operations exposed on
[entries](#entry-concept) will
produce errors in such cases where the [paths](#path) no longer reference the same entity.

The [file system] of an
[entry](#entry-concept) is the
[file system](#file-system)
associated with the [entry](#entry-concept)'s [root](#entry-root).

## 3. Algorithms

To [resolve a relative path] with `abspath` (an [absolute
path](#absolute-path)) and
`path` (an [absolute
path](#absolute-path), a
[relative path](#relative-path), or the empty string), perform the following steps.
They return an [absolute path](#absolute-path).

1. If `path` is an [absolute
 path](#absolute-path),
 return `path`.

2. Let `abspath segments` be the result of [strictly
 splitting](https://infra.spec.whatwg.org/#strictly-split) `abspath` on \'/\' (U+002F SOLIDUS).

 [note:] The first string will be empty.

3. Let `path segments` be the result of [strictly
 splitting](https://infra.spec.whatwg.org/#strictly-split) `path` on \'/\' (U+002F SOLIDUS).

4. For each `segment` in `path segments`, switch
 on `segment`:

 empty string

 : Continue.

 \'.\' (U+002E FULL STOP)

 : Continue.

 \'..\' (U+002E FULL STOP, U+002E FULL STOP)

 : Remove the last member of `abspath segments` unless
 it is the only member.

 Otherwise

 : Append `segment` to `abspath segments`.

5. Return `abspath segments` joined by \'/\' (U+002F
 SOLIDUS).

To [evaluate a path] with `directory` (an [root
directory](#root-directory))
and `path` (an [absolute
path](#absolute-path)), perform
the following steps. They return a [file](#file), [directory](#directory), or failure.

1. Let `segments` be the result of [strictly
 splitting](https://infra.spec.whatwg.org/#strictly-split) `path` on \'/\' (U+002F SOLIDUS).

2. Remove the first entry from `segments`.

 [note:] Since `path` was an [absolute
 path](#absolute-path), this
 first entry will always be empty.

3. For each `segment` in `segments`, switch on
 `segment`:

 empty string

 : Continue.

 \'.\' (U+002E FULL STOP)

 : Continue.

 \'..\' (U+002E FULL STOP, U+002E FULL STOP)

 : Let `directory` be `directory`'s
 [parent](#parent), or
 `directory` if none.

 Otherwise

 : Run these steps:

 1. Let `item` be the member of
 `directory` with [name](#name) equal to `segment`, or return
 failure if none.

 2. If `segment` is the last item in
 `segments`, return `item`.

 3. If `item` is a [file](#file), return failure.

 4. Let `directory` be `item`.

## [4. ][The [`File`](https://w3c.github.io/FileAPI/#dfn-file) Interface]
EDITORIAL: This section should be merged
into [\[FileAPI\]](#biblio-fileapi "File API") once
it is complete.

```
partial interface File {
 readonly attribute USVString webkitRelativePath;
};
```

The [`webkitRelativePath`]
getter steps are to return
[this](https://webidl.spec.whatwg.org/#this)'s [relative
path](#relative-path), or the
empty string if not specified.

## 5. HTML: Forms

EDITORIAL: This section should be merged
into [\[HTML\]](#biblio-html "HTML Standard") once
it is complete. Sections such as the steps to [construct the entry
list](https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#constructing-the-form-data-set) need to be extended to include the
[`webkitRelativePath`](#dom-file-webkitrelativepath) property.

```
partial interface HTMLInputElement {
 attribute boolean webkitdirectory;
 readonly attribute FrozenArray<FileSystemEntry> webkitEntries;
};
```

When an
[`input`](https://html.spec.whatwg.org/multipage/input.html#the-input-element) element's
[`type`](https://html.spec.whatwg.org/multipage/input.html#attr-input-type) attribute is in the [File
Upload](https://html.spec.whatwg.org/multipage/forms.html#file-upload-state-(type=file)) state, the rules in this section apply.

The
[`webkitdirectory`](#dom-htmlinputelement-webkitdirectory) attribute is a boolean attribute that indicates whether
the user is to be allowed to select a directory rather than a file or
files. When specified, the behavior on the selection of a directory is
as if all files with that directory as an ancestor were selected. In
addition, the
[`webkitRelativePath`](#dom-file-webkitrelativepath) property of each
[`File`](https://w3c.github.io/FileAPI/#dfn-file) is set to a [relative
path](#relative-path) starting
from (and including) the selected directory to the file.

Given the following directory
structure:

 documents/
 to_upload/
 a/
 b/
 1.txt
 2.txt
 3.txt
 not_uploaded.txt

If the `to_upload` directory was selected, then
[`files`](https://html.spec.whatwg.org/multipage/input.html#dom-input-files) would include:

- An entry with
 [`name`](https://w3c.github.io/FileAPI/#dfn-name) == \"`1.txt`\" and
 [`webkitRelativePath`](#dom-file-webkitrelativepath) == \"`to_upload/a/b/1.txt`\"

- An entry with
 [`name`](https://w3c.github.io/FileAPI/#dfn-name) == \"`2.txt`\" and
 [`webkitRelativePath`](#dom-file-webkitrelativepath) == \"`to_upload/a/b/2.txt`\"

- An entry with
 [`name`](https://w3c.github.io/FileAPI/#dfn-name) == \"`3.txt`\" and
 [`webkitRelativePath`](#dom-file-webkitrelativepath) == \"`to_upload/a/3.txt`\"

[note:] A user agent could represent any hierarchical data as
directories during a selection operation. For example, on a device that
does not expose a native file system directly to the user, photo albums
could be presented as directories if `"image/*"` is specified for the
[`accept`](https://html.spec.whatwg.org/multipage/input.html#dom-input-accept) attribute.

Inspecting the
[`webkitRelativePath`](#dom-file-webkitrelativepath) properties after a directory is selected with an
[`input`](https://html.spec.whatwg.org/multipage/input.html#the-input-element) element:

```
<input id=b type=file webkitdirectory>
```

```
document.querySelector('#b').addEventListener('change', e => {
 for (file entry of e.target.files) {
 console.log(file.name, file.webkitRelativePath);
 }
});
```

[`webkitEntries`](#dom-htmlinputelement-webkitentries) IDL attribute allows scripts to access the element's
selected entries. On getting, if the IDL attribute applies, it must
return an array of
[`FileSystemEntry`](#filesystementry) objects that represent the current [selected
files](https://html.spec.whatwg.org/multipage/forms.html#concept-input-type-file-selected) (including directories, if permitted). If the IDL
attribute does not apply, then it must instead return null.

Enumerating entries using
[`webkitEntries`](#dom-htmlinputelement-webkitentries):

```
<input id=a type=file multiple>
```

```
document.querySelector('#a').addEventListener('change', e => {
 for (const entry of e.target.webkitEntries) {
 handleEntry(entry);
 }
});
```

INTEROP: In Chrome,
[`webkitEntries`](#dom-htmlinputelement-webkitentries) is only populated as the result of a drag-and-drop
operation, not when the element is clicked. Should we fix this so it is
always populated?

INTEROP: In Chrome, if
[`webkitdirectory`](#dom-htmlinputelement-webkitdirectory) is specified on a
[`HTMLInputElement`](https://html.spec.whatwg.org/multipage/input.html#htmlinputelement),
[`webkitEntries`](#dom-htmlinputelement-webkitentries) is not populated; the
[`files`](https://html.spec.whatwg.org/multipage/input.html#dom-input-files) collection and
[`webkitRelativePath`](#dom-file-webkitrelativepath) properties must be used instead to reconstruct the
directory structure. Should we fix this so it is always populated?

## 6. HTML: Drag and drop

EDITORIAL: This section should be merged
into [\[HTML\]](#biblio-html "HTML Standard") once
it is complete.

During a *drag-and-drop operation*, [file](#file) and [directory](#directory) items are associated with
[entries](#entry-concept). Each
[entry](#entry-concept) is a
member of a [root directory](#root-directory) unique to the [drag data
store](https://html.spec.whatwg.org/multipage/interaction.html#drag-data-store).

Additionally, each [directory](#directory) item is represented in the [drag data store item
list](https://html.spec.whatwg.org/multipage/interaction.html#drag-data-store-item-list) as an item whose
[kind](https://html.spec.whatwg.org/multipage/interaction.html#the-drag-data-item-kind) is *File*. If it is accessed via
[`getAsFile()`](https://html.spec.whatwg.org/multipage/dnd.html#dom-datatransferitem-getasfile) a zero-length
[`File`](https://w3c.github.io/FileAPI/#dfn-file) is returned.

[note:] A user agent could represent any hierarchical data as
files and directories during a drag-and-drop operation. For example,
audio data stored in a relational database with separate tables for
albums metadata and blobs for tracks could be exposed to script as
directories and files when dragged from a media player application.

```
partial interface DataTransferItem {
 FileSystemEntry? webkitGetAsEntry();
};
```

The [`webkitGetAsEntry()`] method steps are:

1. Let `store` be
 [this](https://webidl.spec.whatwg.org/#this)'s
 [`DataTransfer`](https://html.spec.whatwg.org/multipage/dnd.html#datatransfer) object's [drag data
 store](https://html.spec.whatwg.org/multipage/interaction.html#drag-data-store).

2. If `store`'s [drag data store
 mode](https://html.spec.whatwg.org/multipage/interaction.html#drag-data-store) is not [read/write
 mode](https://html.spec.whatwg.org/multipage/interaction.html#concept-dnd-rw) or [read-only
 mode](https://html.spec.whatwg.org/multipage/interaction.html#concept-dnd-ro), return null and abort these steps.

3. Let `item` be the item in `store`'s [drag data
 store item
 list](https://html.spec.whatwg.org/multipage/interaction.html#drag-data-store-item-list) that
 [this](https://webidl.spec.whatwg.org/#this) represents.

4. If `item`'s
 [kind](https://html.spec.whatwg.org/multipage/interaction.html#the-drag-data-item-kind) is not *File*, then return null and abort these
 steps.

5. Return a new
 [`FileSystemEntry`](#filesystementry) object representing the
 [entry](#entry-concept).

Handling drag and drop of files and
directories:

```
elem.addEventListener('dragover', e => {
 // Prevent navigation.
 e.preventDefault();
});
elem.addEventListener('drop', e => {
 // Prevent navigation.
 e.preventDefault();

 // Process all of the items.
 for (const item of e.dataTransfer.items) {
 // kind will be 'file' for file/directory entries.
 if (item.kind === 'file') {
 const entry = item.webkitGetAsEntry();
 handleEntry(entry);
 }
 }
});
```

## 7. Files and Directories

WEB COMPAT: The legacy
[`TypeMismatchError`](https://webidl.spec.whatwg.org/#typemismatcherror) has been replaced in most specifications by
[`TypeError`](https://webidl.spec.whatwg.org/#exceptiondef-typeerror), but the name differs. Is it compatible to switch here
as well?

```
callback ErrorCallback = undefined (DOMException err);
```

An
[`ErrorCallback`](#callbackdef-errorcallback) function is used for operations that may return an
error asynchronously.

The [task
source](https://html.spec.whatwg.org/multipage/webappapis.html#task-source) used for [tasks that are
queued](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) in steps below is not defined. Chromium-based browsers
appear to use the following:

- The [file reading task
 source](https://w3c.github.io/FileAPI/#fileReadingTaskSource)
 [\[FileAPI\]](#biblio-fileapi "File API"), for
 [`readEntries()`](#dom-filesystemdirectoryreader-readentries) success and error callbacks. (The Chromium
 implementation calls this `TaskType::kFileReading`.)

- The [DOM manipulation task
 source](https://html.spec.whatwg.org/multipage/webappapis.html#dom-manipulation-task-source)
 [\[HTML\]](#biblio-html "HTML Standard")
 elsewhere. (The Chromium implementation uses
 `TaskType::kMiscPlatformAPI` which targets the same underlying task
 queue as `TaskType::kDOMManipulation`.)

### 7.1. The [`FileSystemEntry` Interface]
```
[Exposed=Window]
interface FileSystemEntry {
 readonly attribute boolean isFile;
 readonly attribute boolean isDirectory;
 readonly attribute USVString name;
 readonly attribute USVString fullPath;
 readonly attribute FileSystem filesystem;

 undefined getParent(optional FileSystemEntryCallback successCallback,
 optional ErrorCallback errorCallback);
};
```

An [`FileSystemEntry`](#filesystementry) has an associated
[entry](#entry-concept).

The [`isFile`] getter steps
are to return true if
[this](https://webidl.spec.whatwg.org/#this) is a [file entry](#file-entry) and false otherwise.

The [`isDirectory`]
getter steps are to return true if
[this](https://webidl.spec.whatwg.org/#this) is a [directory
entry](#directory-entry) and
false otherwise.

The [`name`] getter steps
are to return
[this](https://webidl.spec.whatwg.org/#this)'s [name](#entry-name).

The [`fullPath`]
getter steps are to return
[this](https://webidl.spec.whatwg.org/#this)'s [full path](#full-path).

The [`filesystem`]
getter steps are to return
[this](https://webidl.spec.whatwg.org/#this)'s [file
system](#entry-file-system).

[`getParent(``successCallback``, ``errorCallback``)`]
method steps are:

1. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run these steps:

 1. Let `path` be the result of [resolving a relative
 path](#resolve-a-relative-path) with
 [this](https://webidl.spec.whatwg.org/#this)'s [full path](#full-path) and \'..\'.

 2. Let `item` be the result of [evaluating a
 path](#evaluate-a-path) with
 [this](https://webidl.spec.whatwg.org/#this)'s [root](#entry-root) and `path`.

 3. If `item` is failure, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`NotFoundError`](https://webidl.spec.whatwg.org/#notfounderror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 4. Let `entry` be a new [directory
 entry](#directory-entry) with `item`'s
 [name](#directory-name)
 as [name](#entry-name) and
 `path` as [full path](#full-path).

 5. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `successCallback` with « a new
 [`FileSystemDirectoryEntry`](#filesystemdirectoryentry) object associated with `entry` » and
 \"`report`\".

[note:] An error is possible if files have been modified on
disk since the
[`FileSystemEntry`](#filesystementry) was created.

Handling an entry:

```
function handleEntry(entry) {
 console.log('name: ' + entry.name);
 console.log('path: ' + entry.fullPath);
 if (entry.isFile) {
 console.log('... is a file');
 } else if (entry.isDirectory) {
 console.log('... is a directory');
 }
}
```

Helper function to adapt
[`getParent()`](#dom-filesystementry-getparent) for use with
[Promises](https://tc39.github.io/ecma262/#sec-promise-objects)
[\[ECMA-262\]](#biblio-ecma-262 "ECMAScript Language Specification"):

```
function getParentAsPromise(entry) {
 return new Promise((resolve, reject) => {
 entry.getParent(resolve, reject);
 });
}
```

### 7.2. The [`FileSystemDirectoryEntry` Interface]
```
[Exposed=Window]
interface FileSystemDirectoryEntry : FileSystemEntry {
 FileSystemDirectoryReader createReader();
 undefined getFile(optional USVString? path,
 optional FileSystemFlags options = ,
 optional FileSystemEntryCallback successCallback,
 optional ErrorCallback errorCallback);
 undefined getDirectory(optional USVString? path,
 optional FileSystemFlags options = ,
 optional FileSystemEntryCallback successCallback,
 optional ErrorCallback errorCallback);
};

dictionary FileSystemFlags {
 boolean create = false;
 boolean exclusive = false;
};

callback FileSystemEntryCallback = undefined (FileSystemEntry entry);
```

[note:] The
[`create`](#dom-filesystemflags-create) member of
[`FileSystemFlags`](#dictdef-filesystemflags) and the associated behavior are included for
compatibility with existing implementations, even though there is no
useful behavior when the flag is specified. Similarly, the
[`exclusive`](#dom-filesystemflags-exclusive) member is not explicitly referenced, but the binding
behavior is observable from script if an object with a getter is passed.

A
[`FileSystemDirectoryEntry`](#filesystemdirectoryentry)'s associated
[entry](#entry-concept) is a
[directory entry](#directory-entry).

The [`createReader()`] method steps are:

1. Return a newly created
 [`FileSystemDirectoryReader`](#filesystemdirectoryreader) object associated with [directory
 entry](#directory-entry).

[`getFile(``path``, ``options``, ``successCallback``, ``errorCallback``)`]
method steps are:

1. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run these steps:

 1. If `path` is undefined or null let `path`
 be the empty string.

 2. If `path` is not a [valid
 path](#valid-path), [queue
 a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`TypeMismatchError`](https://webidl.spec.whatwg.org/#typemismatcherror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 3. If `options`'s
 [`create`](#dom-filesystemflags-create) member is true, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`SecurityError`](https://webidl.spec.whatwg.org/#securityerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 4. Let `path` be the result of [resolving a relative
 path](#resolve-a-relative-path) with
 [this](https://webidl.spec.whatwg.org/#this)'s [full path](#full-path) and `path`.

 5. Let `item` be the result of [evaluating a
 path](#evaluate-a-path) with
 [this](https://webidl.spec.whatwg.org/#this)'s [root](#entry-root) and `path`.

 6. If `item` is failure, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`NotFoundError`](https://webidl.spec.whatwg.org/#notfounderror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 7. If `item` is not a [file](#file), [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`TypeMismatchError`](https://webidl.spec.whatwg.org/#typemismatcherror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 8. Let `entry` be a new [file
 entry](#file-entry) with
 `item`'s [name](#file-name) as [name](#entry-name) and `path` as [full
 path](#full-path).

 9. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `successCallback` (if given) with «
 a new
 [`FileSystemFileEntry`](#filesystemfileentry) object associated with `entry` » and
 \"`report`\".

[`getDirectory(``path``, ``options``, ``successCallback``, ``errorCallback``)`]
method steps are:

1. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run these steps:

 1. If `path` is undefined or null let `path`
 be the empty string.

 2. If `path` is not a [valid
 path](#valid-path), [queue
 a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`TypeMismatchError`](https://webidl.spec.whatwg.org/#typemismatcherror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 3. If `options`'s
 [`create`](#dom-filesystemflags-create) member is true, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`SecurityError`](https://webidl.spec.whatwg.org/#securityerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`, and abort these steps.

 4. Let `path` be the result of [resolving a relative
 path](#resolve-a-relative-path) with
 [this](https://webidl.spec.whatwg.org/#this)'s [full path](#full-path) and `path`.

 5. Let `item` be the result of [evaluating a
 path](#evaluate-a-path) with
 [this](https://webidl.spec.whatwg.org/#this)'s [root](#entry-root) and `path`.

 6. If `item` is failure, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`NotFoundError`](https://webidl.spec.whatwg.org/#notfounderror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 7. If `item` is not a
 [directory](#directory),
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`TypeMismatchError`](https://webidl.spec.whatwg.org/#typemismatcherror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 8. Let `entry` be a new [directory
 entry](#directory-entry) with `item`'s
 [name](#directory-name) as [name](#entry-name) and `path` as [full
 path](#full-path).

 9. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `successCallback` (if given) with «
 a new
 [`FileSystemDirectoryEntry`](#filesystemdirectoryentry) associated with `entry` » and
 \"`report`\".

Helper functions to adapt
[`getFile()`](#dom-filesystemdirectoryentry-getfile) and
[`getDirectory()`](#dom-filesystemdirectoryentry-getdirectory) for use with
[Promises](https://tc39.github.io/ecma262/#sec-promise-objects)
[\[ECMA-262\]](#biblio-ecma-262 "ECMAScript Language Specification"):

```
function getFileAsPromise(entry, path) {
 return new Promise((resolve, reject) => {
 entry.getFile(path, , resolve, reject);
 });
}
function getDirectoryAsPromise(entry, path) {
 return new Promise((resolve, reject) => {
 entry.getDirectory(path, , resolve, reject);
 });
}
```

### 7.3. The [`FileSystemDirectoryReader` Interface]
```
[Exposed=Window]
interface FileSystemDirectoryReader {
 undefined readEntries(FileSystemEntriesCallback successCallback,
 optional ErrorCallback errorCallback);
};
callback FileSystemEntriesCallback = undefined (sequence<FileSystemEntry> entries);
```

[`FileSystemDirectoryReader`](#filesystemdirectoryreader) has an associated
[entry] (a
[directory entry](#directory-entry)), an associated
[directory]
(initially null), a [reading
flag]
(initially false), a [done flag] (initially false), and a [reader
error]
(initially null).

[`readEntries(``successCallback``, ``errorCallback``)`] method steps are:

1. If [this](https://webidl.spec.whatwg.org/#this)'s [reading
 flag](#filesystemdirectoryreader-reading-flag) is true, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` with « a newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`InvalidStateError`](https://webidl.spec.whatwg.org/#invalidstateerror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

2. If [this](https://webidl.spec.whatwg.org/#this)'s [reader
 error](#filesystemdirectoryreader-reader-error) is not null, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with «
 [reader
 error](#filesystemdirectoryreader-reader-error) » and \"`report`\", and abort these steps.

3. If [this](https://webidl.spec.whatwg.org/#this)'s [done
 flag](#filesystemdirectoryreader-done-flag) is true, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `successCallback` with an empty
 [list](https://infra.spec.whatwg.org/#list) and \"`report`\", and abort these steps.

4. Set [this](https://webidl.spec.whatwg.org/#this)'s [reading
 flag](#filesystemdirectoryreader-reading-flag) to true.

5. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run these steps:

 1. If [this](https://webidl.spec.whatwg.org/#this)'s
 [directory](#filesystemdirectoryreader-directory) is null, then:

 1. Let `dir` be the result of [evaluating a
 path](#evaluate-a-path) with
 [this](https://webidl.spec.whatwg.org/#this)'s
 [entry](#filesystemdirectoryreader-entry)'s [root](#entry-root) and [full
 path](#full-path).

 2. If `dir` is failure, then:

 1. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to run these steps:

 1. Let `error` be a newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`NotFoundError`](https://webidl.spec.whatwg.org/#notfounderror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

 2. Set
 [this](https://webidl.spec.whatwg.org/#this)'s [reader
 error](#filesystemdirectoryreader-reader-error) to `error`.

 3. Set
 [this](https://webidl.spec.whatwg.org/#this)'s [reading
 flag](#filesystemdirectoryreader-reading-flag) to false.

 4. [Invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if
 given) with « `error` » and \"`report`\".

 2. Abort these steps.

 3. Set
 [this](https://webidl.spec.whatwg.org/#this)'s
 [directory](#filesystemdirectoryreader-directory) to `dir`.

 2. Let `entries` be a non-zero number of entries from
 [this](https://webidl.spec.whatwg.org/#this)'s
 [directory](#filesystemdirectoryreader-directory) that have not yet been produced by this
 [`FileSystemDirectoryReader`](#filesystemdirectoryreader), if any.

 3. If the previous step failed (for example, the
 [directory](#directory)
 was deleted or permission is denied), then:

 1. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to run these steps:

 1. Let `error` be a an appropriate
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException).

 2. Set
 [this](https://webidl.spec.whatwg.org/#this)'s [reader
 error](#filesystemdirectoryreader-reader-error) to `error`.

 3. Set
 [this](https://webidl.spec.whatwg.org/#this)'s [reading
 flag](#filesystemdirectoryreader-reading-flag) to false.

 4. [Invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given)
 with « `error` » and \"`report`\".

 2. Abort these steps.

 4. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to run these steps:

 1. If `entries` is empty, then set
 [this](https://webidl.spec.whatwg.org/#this)'s [done
 flag](#filesystemdirectoryreader-done-flag) to true.

 2. Set
 [this](https://webidl.spec.whatwg.org/#this)'s [reading
 flag](#filesystemdirectoryreader-reading-flag) to false.

 3. [Invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `successCallback` with «
 `entries` » and \"`report`\".

[NOTE:] The use of the the [reading
flag](#filesystemdirectoryreader-reading-flag) prevents multiple copies of the [in
parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel) steps above from executing simultaneously. This
obviates the need to specify a [parallel
queue](https://html.spec.whatwg.org/multipage/infrastructure.html#parallel-queue).

Enumerating a directory:

```
const reader = dirEntry.createReader();
const doBatch = () => {

 // Read a batch.
 reader.readEntries(entries => {

 // Complete?
 if (entries.length === 0) {
 return;
 }

 // Process the batch.
 entries.forEach(handleEntry);

 // Read the next batch.
 doBatch();

 }, error => console.warn(error));
};

// Start reading
doBatch();
```

Helper function to adapt
[`FileSystemDirectoryReader`](#filesystemdirectoryreader) for use with
[Promises](https://tc39.github.io/ecma262/#sec-promise-objects)
[\[ECMA-262\]](#biblio-ecma-262 "ECMAScript Language Specification"):

```
function getEntriesAsPromise(dirEntry) {
 return new Promise((resolve, reject) => {
 const result = ;
 const reader = dirEntry.createReader();
 const doBatch = () => {
 reader.readEntries(entries => {
 if (entries.length > 0) {
 entries.forEach(e => result.push(e));
 doBatch();
 } else {
 resolve(result);
 }
 }, reject);
 };
 doBatch();
 });
}
```

Helper function to adapt
[`FileSystemDirectoryReader`](#filesystemdirectoryreader) for use with
[AsyncIterators](https://tc39.github.io/ecma262/#sec-asynciterator-interface)
[\[ECMA-262\]](#biblio-ecma-262 "ECMAScript Language Specification"):

```
async function* getEntriesAsAsyncIterator(dirEntry) {
 const reader = dirEntry.createReader();
 const getNextBatch = () => new Promise((resolve, reject) => {
 reader.readEntries(resolve, reject);
 });

 let entries;
 do {
 entries = await getNextBatch();
 for (const entry of entries) {
 yield entry;
 }
 } while (entries.length > 0);
}
```

This allows for ordered asynchronous traversal of a directory tree using
`for-await-of`:

```
async function show(entry) {
 console.log(entry.fullPath);
 if (entry.isDirectory) {
 for await (const e of getEntriesAsAsyncIterator(entry)) {
 await show(e);
 }
 }
}
```

### 7.4. The [`FileSystemFileEntry` Interface]
```
[Exposed=Window]
interface FileSystemFileEntry : FileSystemEntry {
 undefined file(FileCallback successCallback,
 optional ErrorCallback errorCallback);
};
callback FileCallback = undefined (File file);
```

A
[`FileSystemFileEntry`](#filesystemfileentry)'s associated
[entry](#entry-concept) is a
[file entry](#file-entry).

[`file(``successCallback``, ``errorCallback``)`] method
steps are:

1. [In
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel), run these steps:

 1. Let `item` be the result of [evaluating a
 path](#evaluate-a-path) with
 [this](https://webidl.spec.whatwg.org/#this)'s [root](#entry-root) and [full path](#full-path).

 2. If `item` is failure, [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`NotFoundError`](https://webidl.spec.whatwg.org/#notfounderror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 3. If `item` is a
 [directory](#directory),
 [queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `errorCallback` (if given) with « a
 newly
 [created](https://webidl.spec.whatwg.org/#dfn-create-exception)
 \"[`TypeMismatchError`](https://webidl.spec.whatwg.org/#typemismatcherror)\"
 [`DOMException`](https://webidl.spec.whatwg.org/#idl-DOMException) » and \"`report`\", and abort these steps.

 4. [Queue a
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-task) to
 [invoke](https://webidl.spec.whatwg.org/#invoke-a-callback-function) `successCallback` with « a new
 [`File`](https://w3c.github.io/FileAPI/#dfn-file) object representing `item` » and
 \"`report`\".

Read the contents of a dropped file
using
[`FileReader`](https://w3c.github.io/FileAPI/#dfn-filereader):

```
function readFileEntry(entry) {
 entry.file(file => {
 const reader = new FileReader();
 reader.readAsText(file);
 reader.onerror = error => console.warn(error);
 reader.onload = () => {
 console.log(reader.result);
 };
 }, error => console.warn(error));
}
```

Helper function to adapt
[`file()`](#dom-filesystemfileentry-file) for use with
[Promises](https://tc39.github.io/ecma262/#sec-promise-objects)
[\[ECMA-262\]](#biblio-ecma-262 "ECMAScript Language Specification"):

```
function fileAsPromise(entry) {
 return new Promise((resolve, reject) => {
 entry.file(resolve, reject);
 });
}
```

### 7.5. The [`FileSystem` Interface]
```
[Exposed=Window]
interface FileSystem {
 readonly attribute USVString name;
 readonly attribute FileSystemDirectoryEntry root;
};
```

A [`FileSystem`](#filesystem) has an associated [file
system](#file-system).

The [`name`] getter steps are to
return [this](https://webidl.spec.whatwg.org/#this)'s [name](#file-system-name).

The [`root`] getter steps are to
return a
[`FileSystemDirectoryEntry`](#filesystemdirectoryentry) associated with
[this](https://webidl.spec.whatwg.org/#this)'s [root](#file-system-root).

## 8. Acknowledgements

This specification is based heavily on the work of Eric Uhrhane in
[\[file-system-api\]](#biblio-file-system-api "File API: Directories and System"),
which introduced the
[`FileSystemEntry`](#filesystementry) types.

Thanks to Tab Atkins, Jr. for creating and maintaining
[Bikeshed](https://github.com/tabatkins/bikeshed), the specification
authoring tool used to create this document.

And thanks to Ali Alabbas, Philip Jägenstedt, Marijn Kruisselbrink, Olli
Pettay, and Kent Tamura for suggestions, reviews, and other feedback.
