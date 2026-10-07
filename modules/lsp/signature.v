module lsp

import modules.analysis { Signature }
import modules.hir { Span }

pub struct SignatureCapabilities {
pub:
	information ?SignatureInfoCapabilities @[json: 'signatureInformation']
}

pub struct SignatureInfoCapabilities {
pub:
	documentation_format ?[]string              @[json: 'documentationFormat']
	parameters           ?ParameterCapabilities @[json: 'parameterInformation']
}

pub struct ParameterCapabilities {
pub:
	label_offsets bool @[json: 'labelOffsetSupport']
}

pub struct SignatureProvider {
pub:
	trigger_characters []string = ['(', ','] @[json: 'triggerCharacters']
}

pub struct SignatureOptions {
pub:
	format  MarkupKind
	offsets bool
}

pub fn (c SignatureCapabilities) options() SignatureOptions {
	info := c.information or { return SignatureOptions{} }
	parameters := info.parameters or { ParameterCapabilities{} }
	format := MarkupKind.preferred(info.documentation_format)
	return SignatureOptions{format, parameters.label_offsets}
}

pub type LabelOffsets = [2]u32

pub struct ParameterInformation[T] {
pub:
	label T
}

pub struct SignatureInformation[T] {
pub:
	label         string
	documentation ?MarkupContent
	parameters    []ParameterInformation[T]
}

pub struct SignatureHelp[T] {
pub:
	signatures       []SignatureInformation[T]
	active_signature u32  @[json: 'activeSignature']
	active_parameter ?u32 @[json: 'activeParameter']
}

pub fn (o SignatureOptions) report[T](help Signature) SignatureHelp[T] {
	$if T !is string && T !is LabelOffsets {
		$compile_error('expected string or LabelOffsets')
	}
	label := help.signature()
	mut parameters := []ParameterInformation[T]{cap: help.parameters.len}
	mut cursor := LabelCursor{ text: label }
	for span in help.parameters {
		$if T is string {
			value := label[span.start..span.end]
			parameters << lsp.ParameterInformation[T]{value}
		} $else {
			next, offsets := cursor.range(span)
			cursor = next
			parameters << lsp.ParameterInformation[T]{offsets}
		}
	}
	content := help.documentation()
	documentation := if content.len == 0 {
		?MarkupContent(none)
	} else {
		?MarkupContent(MarkupContent{o.format, content})
	}
	active := if help.active < 0 { ?u32(none) } else { ?u32(u32(help.active)) }
	signature := lsp.SignatureInformation[T]{label, documentation, parameters}
	return lsp.SignatureHelp[T]{[signature], 0, active}
}

struct LabelCursor {
	text   string
	offset int
	units  u32
}

fn (c LabelCursor) range(span Span) (LabelCursor, LabelOffsets) {
	mut offset, mut units := c.offset, c.units
	mut start := c.units
	for offset < span.end {
		if offset == span.start { start = units }
		byte := c.text[offset]
		units += u32(byte & 0xc0 != 0x80) + u32(byte >= 0xf0)
		offset++
	}
	if span.start == span.end { start = units }
	return LabelCursor{c.text, offset, units}, LabelOffsets([start, units]!)
}
