module project

struct FileName {
	text string
	stem int
}

fn FileName.new(text string, extension string) FileName {
	length := match text.ends_with(extension) {
		true { extension.len }
		false { '.v'.len }
	}
	return FileName{text, text.len - length}
}

fn (f FileName) defined(start int, defines map[string]bool) bool {
	if start >= f.stem {
		return false
	}
	feature := f.text[start..f.stem]
	return feature in defines
}

fn (f FileName) override(c &BuildConfig) ?string {
	if define_suffixes.any(f.text.contains(it)) {
		return none
	}
	end := f.stem + 1
	rule := c.suffix_at(f.text, end) or { return none }
	if !rule.enabled {
		return none
	}
	return f.text[..end - rule.marker.len]
}

fn (f FileName) shadowed(overrides map[string]bool) bool {
	suffix := Suffix{'_default.', true}
	end := f.stem + 1
	if !suffix.matches(f.text, end) {
		return false
	}
	base := f.text[..end - suffix.marker.len]
	return base in overrides
}

fn (s Suffix) matches(file string, end int) bool {
	start := end - s.marker.len
	mut matched := start >= 0
	mut offset := 0
	for matched && offset < s.marker.len {
		matched = file[start + offset] == s.marker[offset]
		offset++
	}
	return matched
}
