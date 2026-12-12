module protocol

import modules.analysis { Folding }
import modules.lsp { FoldingRange }
import modules.rpc { Payload }
import modules.testkit.text as textkit { TextModel }
import modules.text { Encoding, Position }

pub struct FoldingModel {
pub:
	source    string
	encoding  Encoding = .utf16
	line_only bool
	limit     ?int
	kinds     []string = ['region', 'comment', 'imports']
}

pub fn (m FoldingModel) verify(folds []Folding) ! {
	mut previous := 0
	mut ends := []int{}
	for fold in folds {
		start, end := fold.start, fold.end
		if start < previous || start >= end || end > m.source.len {
			return error('invalid folding interval')
		}
		if m.source[start] & 0xc0 == 0x80 { return error('fold start') }
		if end < m.source.len && m.source[end] & 0xc0 == 0x80 {
			return error('fold end')
		}
		for ends.len > 0 && ends.last() <= start { ends.delete_last() }
		outer := ends[ends.len - 1] or { m.source.len }
		if end > outer { return error('crossing folds') }
		ends << end
		previous = start
	}
}

pub fn (m FoldingModel) report(folds []Folding, payload Payload) ! {
	scalars := TextModel{m.source}
	mut positions := map[int]Position{}
	mut line_ends := map[int]int{}
	for boundary in scalars.boundaries(m.encoding) {
		positions[boundary.offset] = boundary.position
		line_ends[boundary.position.line] = boundary.offset
	}
	projected := folds.map(m.project(it, positions, line_ends)!)
	mut expected := projected.filter(it.end_line > it.start_line)
	if m.line_only {
		expected = FoldingModel.by_line(expected)
	}
	if limit := m.limit { expected.trim(limit) }
	assert payload.decode[[]FoldingRange]()! == expected
}

fn (m FoldingModel) project(fold Folding, positions map[int]Position,
	line_ends map[int]int) !FoldingRange {
	start := positions[fold.start] or { return error('invalid fold start') }
	end := positions[fold.end] or { return error('invalid fold end') }
	name := fold.kind.str()
	kind := if name in m.kinds { ?string(name) } else { none }
	mut last := end.line
	if m.line_only {
		line_end := line_ends[end.line]
		tail := m.source[fold.end..line_end].trim_space()
		boundary := fold.kind == .region || end.character == 0 || tail.len > 0
		last -= int(boundary)
	}
	start_column := if !m.line_only { ?int(start.character) } else { none }
	end_column := if !m.line_only { ?int(end.character) } else { none }
	return FoldingRange{
		start_line:      start.line
		end_line:        last
		start_character: start_column
		end_character:   end_column
		kind:            kind
	}
}

fn FoldingModel.by_line(items []FoldingRange) []FoldingRange {
	mut selected := map[int]FoldingRange{}
	for item in items {
		previous := selected[item.start_line] or { item }
		longer := item.end_line > previous.end_line
		selected[item.start_line] = if longer { item } else { previous }
	}
	mut result := selected.values()
	result.sort(a.start_line < b.start_line)
	return result
}
