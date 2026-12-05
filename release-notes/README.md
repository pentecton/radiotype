# Release notes

A file `<version>.md` in this folder, for example `1.1.0.md`, is the first part of the notes of
that release. The release pipeline reads it at the commit of the tag and puts it above the
SHA-256 and the list of changes. A release without a file gets only those.

The file is plain Markdown in UTF-8, at most 4,000 bytes, with Unix line ends. A test
(`ReleaseNotesTests`) checks every file here on each push.
