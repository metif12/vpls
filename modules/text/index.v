module text

struct Line {
	start        int
	ascii_prefix int
}

struct Index {
mut:
	lines []Line
}

fn (mut index Index) scan(source string, start int, end int, final bool) {
	mut offset := start
	mut line := start
	mut ascii_end := start
	for offset < end {
		ch := source[offset]
		if ch in [`\r`, `\n`] {
			index.lines << Line{line, ascii_end - line}
			crlf := ch == `\r` && offset + 1 < end && source[offset + 1] == `\n`
			offset += if crlf { 2 } else { 1 }
			line = offset
			ascii_end = offset
			continue
		}
		if offset == ascii_end && ch < 0x80 {
			ascii_end++
		}
		offset++
	}
	if final {
		index.lines << Line{line, ascii_end - line}
	}
}

fn (index &Index) line_at(offset int) int {
	mut low := 0
	mut high := index.lines.len
	for low + 1 < high {
		middle := low + (high - low) / 2
		if index.lines[middle].start > offset {
			high = middle
		} else {
			low = middle
		}
	}
	return low
}
