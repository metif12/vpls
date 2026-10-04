module text

import encoding.utf8

pub fn (s &Snapshot) apply(edits []Edit, encoding Encoding) !&Snapshot {
	if edits.len == 0 {
		return s
	}
	mut current := s.edit(edits[0], encoding)!
	for i in 1 .. edits.len {
		current = current.edit(edits[i], encoding)!
	}
	return current
}

pub fn (s &Snapshot) edit(edit Edit, encoding Encoding) !&Snapshot {
	range := edit.range or {
		if edit.text == s.content {
			return s
		}
		return Snapshot.new(edit.text)
	}
	reversed_lines := range.start.line > range.end.line
	same_line := range.start.line == range.end.line
	reversed_columns := same_line && range.start.character > range.end.character
	if reversed_lines || reversed_columns {
		return error('reversed edit range')
	}
	start := s.offset(range.start, encoding)!
	end := s.offset(range.end, encoding)!
	if !utf8.validate_str(edit.text) {
		return error('replacement must be valid UTF-8')
	}
	previous := unsafe { s.content.substr_unsafe(start, end) }
	if previous == edit.text {
		return s
	}
	prefix := unsafe { s.content.substr_unsafe(0, start) }
	suffix := unsafe { s.content.substr_unsafe(end, s.content.len) }
	content := prefix + edit.text + suffix
	index := s.reindex(content, start, end, edit.text)
	return &Snapshot{index, content}
}

fn (s &Snapshot) reindex(content string, start int, end int, inserted string) Index {
	row := s.index.line_at(start)
	joins_previous := start > 0 && s.content[start - 1] == `\r`
	first := if joins_previous { row - 1 } else { row }
	after := int_min(s.index.lines.len, s.index.line_at(end) + 1)
	capacity := s.index.lines.len + inserted.count('\n') + inserted.count('\r')
	mut index := Index{ lines: []Line{cap: capacity} }
	index.lines << s.index.lines[..first]
	delta := content.len - s.content.len
	final := after == s.index.lines.len
	old_end := if final { s.content.len } else { s.index.lines[after].start }
	index.scan(content, s.index.lines[first].start, old_end + delta, final)
	for i in after .. s.index.lines.len {
		line := s.index.lines[i]
		index.lines << Line{line.start + delta, line.ascii_prefix}
	}
	return index
}
