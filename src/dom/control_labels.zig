//! Crane's UA form-control labels, shared by rendered text and accname.
//! HTML 15.5 leaves localization/masking to the UA. Q62/Q66's Chrome,
//! Firefox and Safari probe (integrator-probes-1023a/ctlfont-*.json) pins
//! these labels; Chrome/Firefox select password mask glyphs, not its value.
pub const submit = "Submit";
pub const reset = "Reset";
// (How wide the control is goes by these two.)
pub const choose_file = @import("platform").FileButton.text;
pub const no_file = @import("platform").FileButton.no_file;
/// After the count of a file input's files when it holds more than one
/// (Blink IDS_FORM_FILE_MULTIPLE_UPLOAD, en-US "$1 files").
pub const multiple_files_suffix = " files";
/// What a details element without a summary shows in its place (style/html.css, `-internal-legend`; Chrome 159 and Firefox 161 say the same).
pub const details = "Details";
pub const password_mask = "\u{2022}";
