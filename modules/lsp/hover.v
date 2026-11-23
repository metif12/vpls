module lsp

import modules.text { Range }

pub struct Hover {
pub:
	contents MarkupContent
	range    Range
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
	if kind == .plaintext {
		return value
	}
	mut width, mut run := 3, 0
	for byte in value {
		run = if byte == `\x60` { run + 1 } else { 0 }
		width = int_max(width, run + 1)
	}
	fence := '`'.repeat(width)
	return '${fence}v\n${value}\n${fence}'
}

pub struct HoverCapabilities {
pub:
	content_format ?[]string @[json: 'contentFormat']
}

pub struct MarkupContent {
pub:
	kind  MarkupKind
	value string
}

pub fn MarkupContent.new(kind MarkupKind, signature string,
	documentation string) MarkupContent {
	mut value := kind.signature(signature)
	if documentation.len > 0 {
		value += '\n\n' + documentation
	}
	return MarkupContent{kind, value}
}
