module text

@[noinit]
pub struct Change {
pub:
	start  int
	before int
	after  int
}

pub fn Change.between(before string, after string) Change {
	limit := int_min(before.len, after.len)
	start := Change.common(before, after, limit, false)
	shared := Change.common(before, after, limit - start, true)
	return Change{start, before.len - shared, after.len - shared}
}

fn Change.common(before string, after string, limit int, suffix bool) int {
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

@[noinit]
pub struct Replacement {
pub:
	start int
	end   int
	text  string
}

fn (s Source) replacement(content string, base int) !Replacement {
	change := Change.between(s.content, content)
	mut start, mut end := change.start, change.before
	for s.splits_position(start) { start-- }
	for s.splits_position(end) { end++ }
	after := change.after + (end - change.before)
	inserted := content.substr_unsafe(start, after)
	if !Source.valid_utf8(inserted) {
		return error('text must be valid UTF-8')
	}
	return Replacement{base + start, base + end, inserted}
}

fn (s Source) splits_position(at int) bool {
	if at == 0 || at >= s.content.len { return false }
	return s.content[at] & 0xc0 == 0x80 || s.inside_crlf(at)
}
