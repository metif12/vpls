module tokens

import modules.analysis { Highlight, Project }
import modules.hir { Span }
import modules.lsp { TokenData, TokenOptions, TokenWriter }
import modules.vfs { FileId }
import modules.text { Snapshot, Encoding, Position }
import modules.testkit.text as textkit { Coordinates, TextModel }

pub struct SemanticTokens {
pub:
	result_id ?string @[json: 'resultId']
	data      []u32
}

pub struct TokenEdit {
pub:
	start        int
	delete_count int @[json: 'deleteCount']
	data         []u32
}

pub struct TokenDelta {
pub:
	result_id string @[json: 'resultId']
	edits     []TokenEdit
}

pub struct TokenModel {
pub:
	text     &Snapshot
	encoding Encoding
}

pub fn (m TokenModel) verify(data []u32) map[int]u32 {
	model := TextModel{m.text.content}
	coordinates := Coordinates(model.boundaries(m.encoding))
	mut kinds := map[int]u32{}
	assert data.len % 5 == 0
	mut line, mut column, mut end := 0, 0, 0
	for index := 0; index < data.len; index += 5 {
		line += int(data[index])
		column = if data[index] == 0 { column } else { 0 }
		column += int(data[index + 1])
		length := int(data[index + 2])
		assert length > 0
		position := Position{line, column}
		start := coordinates.offset(position) or { panic(err) }
		finish := Position{line, column + length}
		next := coordinates.offset(finish) or { panic(err) }
		assert start >= end
		assert next > start
		kinds[start] = data[index + 3]
		end = next
	}
	return kinds
}

pub struct HighlightList {
mut:
	items []Highlight
}

pub fn (mut out HighlightList) write(value Highlight) ! {
	out.items << value
}

pub fn highlights(project &Project, file FileId, range Span) ![]Highlight {
	mut out := HighlightList{}
	project.highlights[tokens.HighlightList](file, range, mut out)!
	return out.items
}

pub fn encode(options TokenOptions, highlights []Highlight, snapshot &Snapshot,
	encoding Encoding) ![]u32 {
	report := render(options, highlights, snapshot, encoding)!
	return report.full(none).decode[SemanticTokens]()!.data
}

pub fn render(options TokenOptions, highlights []Highlight, snapshot &Snapshot,
	encoding Encoding) !TokenData {
	mut output := options.encoder(snapshot, encoding)
	for value in highlights { output.write(value)! }
	return output.finish()
}

pub fn data(values []u32) TokenData {
	mut output := TokenWriter{}
	for value in values { output.number(value) }
	return output.finish()
}

pub fn changed_numbers(before []u32, after []u32) (int, int, int) {
	mut start := 0
	mut left, mut right := before.len, after.len
	for start < left && start < right {
		if before[start] != after[start] { break }
		start++
	}
	for left > start && right > start {
		if before[left - 1] != after[right - 1] { break }
		left--
		right--
	}
	return start, left - start, right
}
