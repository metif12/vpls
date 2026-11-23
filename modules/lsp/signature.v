module lsp

import modules.hir { Inlay }
import modules.analysis { ParameterList, Signature }
import modules.text { Encoding, Position }

pub struct InlayHint {
pub:
	position      Position
	label         string
	kind          int  = 2
	padding_right bool = true @[json: 'paddingRight']
}

pub fn InlayHint.from(position Position, hint Inlay) InlayHint {
	parameter := hint.kind == .parameter
	label := if parameter { hint.label + ':' } else { ': ' + hint.label }
	kind := if parameter { 2 } else { 1 }
	return InlayHint{position, label, kind, parameter}
}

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

pub fn (c SignatureCapabilities) options() SignatureOptions {
	info := c.information or { return SignatureOptions{} }
	parameters := info.parameters or { ParameterCapabilities{} }
	format := MarkupKind.preferred(info.documentation_format)
	return SignatureOptions{format, parameters.label_offsets}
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

pub type LabelOffsets = [2]u32

pub type ParameterLabel = LabelOffsets | string

pub struct ParameterInformation {
pub:
	label ParameterLabel
}

pub struct SignatureInformation {
pub:
	label         string
	documentation ?MarkupContent
	parameters    []ParameterInformation
}

pub struct SignatureHelp {
pub:
	signatures       []SignatureInformation
	active_signature u32  @[json: 'activeSignature']
	active_parameter ?u32 @[json: 'activeParameter']
}

pub fn (o SignatureOptions) report(help Signature) SignatureHelp {
	label := help.signature()
	parameters := o.parameters(label, help.parameters)
	content := help.documentation()
	documentation := if content.len == 0 {
		?MarkupContent(none)
	} else {
		?MarkupContent(MarkupContent{o.format, content})
	}
	active := if help.active < 0 { ?u32(none) } else { ?u32(u32(help.active)) }
	signature := SignatureInformation{label, documentation, parameters}
	return SignatureHelp{[signature], 0, active}
}

fn (o SignatureOptions) parameters(signature string, spans ParameterList) []ParameterInformation {
	if !o.offsets {
		mut names := []ParameterInformation{cap: spans.len}
		for span in spans {
			value := signature.substr_unsafe(span.start, span.end)
			names << ParameterInformation{value}
		}
		return names
	}
	mut items := []ParameterInformation{len: spans.len}
	mut offset, mut units := 0, u32(0)
	for slot, span in spans {
		label := signature.substr_unsafe(span.start, span.end)
		gap := signature.substr_unsafe(offset, span.start)
		start := units + u32(Encoding.utf16.count(gap))
		units = start + u32(Encoding.utf16.count(label))
		offset = span.end
		range := LabelOffsets([start, units]!)
		items[slot] = ParameterInformation{range}
	}
	return items
}
