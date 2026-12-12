module text

import strings

@[noinit]
pub struct Change {
pub:
	start  int
	before int
	after  int
}

enum Edge {
	prefix
	suffix
}

pub fn Change.between(before string, after string) Change {
	limit := int_min(before.len, after.len)
	start := Edge.prefix.common(before, after, limit)
	shared := Edge.suffix.common(before, after, limit - start)
	return Change{start, before.len - shared, after.len - shared}
}

fn (edge Edge) common(before string, after string, limit int) int {
	suffix := edge == .suffix
	mut matched, mut end := 0, limit
	for matched < end {
		middle := matched + (end - matched + 1) / 2
		left := if suffix { before.len - middle } else { matched }
		right := if suffix { after.len - middle } else { matched }
		width := middle - matched
		part := after.substr_unsafe(right, right + width)
		equal := before.substr_unsafe(left, left + width) == part
		if equal {
			matched = middle
		} else {
			end = middle - 1
		}
	}
	return matched
}

pub struct Replacement {
pub:
	start int    @[required]
	end   int    @[required]
	text  string @[required]
}

pub fn Replacement.between(old string, new string, base int) !Replacement {
	s := Source{old}
	change := Change.between(old, new)
	mut start, mut end := change.start, change.before
	for s.splits_position(start) { start-- }
	for s.splits_position(end) { end++ }
	after := change.after + (end - change.before)
	text := Source.new(new.substr_unsafe(start, after))!
	return Replacement{base + start, base + end, text.content}
}

pub fn (e Replacement) changes_lines(source string) bool {
	removed := source.substr_unsafe(e.start, e.end)
	return e.text.contains_any('\r\n') || removed.contains_any('\r\n')
}

fn (s Source) splits_position(at int) bool {
	if at == 0 || at >= s.content.len { return false }
	return s.content[at] & 0xc0 == 0x80 || s.inside_crlf(at)
}

fn (e Replacement) validate(source Source, from int) ! {
	if e.start < from || e.end < e.start || e.end > source.content.len {
		return error('expected ordered replacements within the source')
	}
	if source.splits_position(e.start) || source.splits_position(e.end) {
		return error('replacement splits a character or line ending')
	}
	Source.new(e.text)!
}

pub type Replacements = []Replacement

pub fn (edits Replacements) apply(source string) !string {
	if edits.len == 0 { return source }
	original := Source{source}
	mut out := strings.new_builder(source.len)
	mut at := 0
	for edit in edits {
		edit.validate(original, at)!
		out.write_string2(source.substr_unsafe(at, edit.start), edit.text)
		at = edit.end
	}
	out.write_string(source.substr_unsafe(at, source.len))
	return out.str()
}
