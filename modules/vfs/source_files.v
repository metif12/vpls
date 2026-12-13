module vfs

import modules.sequence { partition_point }

pub interface UriFilter {
	includes(uri string) bool
}

pub struct ChangedUris {
	files    map[string]bool
	prefixes []string
}

pub fn ChangedUris.from(uris []string) ChangedUris {
	mut files := map[string]bool{}
	mut roots := []string{cap: uris.len}
	for uri in uris {
		files[uri] = true
		roots << if uri.ends_with('/') { uri } else { uri + '/' }
	}
	roots.sort()
	mut count := 0
	for prefix in roots {
		if count > 0 && prefix.starts_with(roots[count - 1]) { continue }
		roots[count] = prefix
		count++
	}
	roots.trim(count)
	return ChangedUris{files, roots}
}

pub fn (c ChangedUris) includes(uri string) bool {
	if uri in c.files { return false }
	before := fn (root string, key string) bool { return root <= key }
	slot := partition_point(c.prefixes, uri, before)
	return slot == 0 || !uri.starts_with(c.prefixes[slot - 1])
}

pub type SourceFiles[T] = map[string]T

pub fn (mut files SourceFiles[T]) take[T](uri string) ?T {
	file := files[uri] or { return none }
	files.delete(uri)
	return file
}

pub fn (mut files SourceFiles[T]) prune[T](scope UriFilter) []T {
	mut removed := []T{}
	for uri, file in files {
		if !scope.includes(uri) { removed << file }
	}
	for file in removed { files.delete(file.uri) }
	return removed
}
