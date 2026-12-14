module tokens

import modules.analysis { Highlight, Project }
import modules.hir { Span }
import modules.lsp { TokenData, TokenOptions, TokenWriter }
import modules.vfs { FileId }
import modules.text { Snapshot, Encoding, Position }
import modules.testkit.text as textkit { TextModel }

pub struct SemanticTokens {
pub:
	result_id ?string @[json: 'resultId']
	data      []u32
}

pub fn SemanticTokens.pack(values []u32) TokenData {
	mut output := TokenWriter{}
	for value in values { output.number(value) }
	return output.finish()
}

pub struct TokenEdit {
pub:
	start        int
	delete_count int @[json: 'deleteCount']
	data         []u32
}

fn TokenEdit.between(before []u32, after []u32) TokenEdit {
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
	return TokenEdit{start, left - start, after[start..right]}
}

pub struct TokenDelta {
pub:
	result_id string @[json: 'resultId']
	edits     []TokenEdit
}

pub fn TokenDelta.check(before []u32, after []u32) ! {
	old := SemanticTokens.pack(before)
	current := SemanticTokens.pack(after)
	id := 'quoted "id"'
	delta := current.delta(id, old).decode[TokenDelta]()!
	assert delta.result_id == id
	delta.verify(before, after)
}

pub fn (delta TokenDelta) verify(before []u32, after []u32) {
	assert delta.edits.len == int(before != after)
	if before == after { return }
	edit := delta.edits[0]
	assert edit == TokenEdit.between(before, after)
	mut rebuilt := before.clone()
	rebuilt.delete_many(edit.start, edit.delete_count)
	rebuilt.insert(edit.start, edit.data)
	assert rebuilt == after
}

pub type Highlights = []analysis.Highlight

pub fn Highlights.read(p &Project, file FileId, range Span) !Highlights {
	mut out := Highlights{}
	p.highlights(file, range, mut out)!
	return out
}

pub fn (mut out Highlights) write(value Highlight) ! {
	out << value
}

pub struct TokenModel {
pub:
	text     &Snapshot
	encoding Encoding
}

pub fn (m TokenModel) render(opts TokenOptions, rows Highlights) !TokenData {
	cursor := m.text.cursor(m.encoding)
	mut output := opts.encoder(cursor, m.text.content.len)
	for row in rows { output.write(row)! }
	return output.finish()
}

pub fn (m TokenModel) encode(options TokenOptions, rows Highlights) ![]u32 {
	report := m.render(options, rows)!
	return report.full(none).decode[SemanticTokens]()!.data
}

pub fn (m TokenModel) verify(data []u32) map[int]u32 {
	model := TextModel{m.text.content}
	coordinates := model.boundaries(m.encoding)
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
