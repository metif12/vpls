module lsp

import strings
import modules.analysis { Description }
import modules.text { Range }

pub struct Hover {
pub:
	contents MarkupContent
	range    Range
}

pub struct MarkupContent {
pub:
	kind  MarkupKind
	value string
}

pub struct HoverCapabilities {
pub:
	content_format ?[]string @[json: 'contentFormat']
}

pub enum MarkupKind {
	plaintext
	markdown
}

pub fn MarkupKind.preferred(supported ?[]string) MarkupKind {
	formats := supported or { return .plaintext }
	for format in formats {
		return MarkupKind.from(format) or { continue }
	}
	return .plaintext
}

fn (kind MarkupKind) signature(value string) string {
	if kind == .plaintext { return value }
	mut width, mut run := 3, 0
	for byte in value {
		run = if byte == `\x60` { run + 1 } else { 0 }
		width = int_max(width, run + 1)
	}
	fence := '`'.repeat(width)
	return '${fence}v\n${value}\n${fence}'
}

pub fn (kind MarkupKind) describe(info Description,
	module_path string) MarkupContent {
	signature := if module_path == '' {
		info.signature
	} else {
		'module ${module_path}\n\n${info.signature}'
	}
	header := kind.signature(signature)
	docs := kind.documentation(info) or {
		return MarkupContent{kind, header}
	}
	return MarkupContent{kind, header + '\n\n' + docs.value}
}

fn (kind MarkupKind) documentation(info Description) ?MarkupContent {
	if info.comments == '' { return none }
	lines := info.doc_lines()
	first := lines[0] or { return none }
	if lines.len == 1 {
		return if first == '' { none } else { MarkupContent{kind, first} }
	}
	if kind == .plaintext { return MarkupContent{kind, lines.join('\n')} }
	mut out := strings.new_builder(info.comments.len)
	mut fence := MarkdownFence{}
	mut previous := false
	for i, line in lines {
		prose := fence.prose(line)
		if previous && prose { out.write_string('  ') }
		if i > 0 { out.write_u8(`\n`) }
		out.write_string(line)
		previous = prose && !line.ends_with('  ') && !line.ends_with('\\')
	}
	return MarkupContent{kind, out.str()}
}

struct MarkdownFence {
mut:
	marker u8
	width  int
}

fn (mut f MarkdownFence) prose(line string) bool {
	mut start := 0
	for start < line.len && line[start] == ` ` { start++ }
	if start >= 4 || start == line.len { return false }
	if line[start] == `\t` { return false }
	marker := line[start]
	if marker !in [`\x60`, `~`] { return f.width == 0 && marker != `>` }
	mut end := start + 1
	for end < line.len && line[end] == marker { end++ }
	width := end - start
	if width < 3 { return f.width == 0 }
	tail := line.substr_unsafe(end, line.len)
	if f.width > 0 {
		closing := marker == f.marker && width >= f.width
		if closing && tail.is_blank() { f.width = 0 }
		return false
	}
	if marker == `\x60` && tail.contains_u8(marker) { return true }
	f.marker, f.width = marker, width
	return false
}
