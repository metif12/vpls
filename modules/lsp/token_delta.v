module lsp

pub fn TokenDelta.between(id string, previous []u32, current []u32) TokenDelta {
	mut start := 0
	limit := int_min(current.len, previous.len)
	for start < limit && current[start] == previous[start] {
		start++
	}
	mut end, mut old_end := current.len, previous.len
	for end > start && old_end > start {
		if current[end - 1] != previous[old_end - 1] {
			break
		}
		end--
		old_end--
	}
	mut edits := []TokenEdit{}
	if end != start || old_end != start {
		edits << TokenEdit{start, old_end - start, current[start..end]}
	}
	return TokenDelta{id, edits}
}
