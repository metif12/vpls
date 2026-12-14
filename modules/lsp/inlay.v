module lsp

import modules.analysis { Inlay, ParameterHint, Project }
import modules.text { Encoding, Position }
import modules.hir

pub struct InlayCapabilities {
	resolve ResolveSupport @[json: 'resolveSupport']
}

@[flag]
pub enum HintFields as u8 {
	parts
	tooltip
	location
}

pub fn HintFields.negotiate(client ?InlayCapabilities) HintFields {
	caps := client or { return HintFields.zero() }
	properties := caps.resolve.properties
	mut fields := complete_hint
	if 'tooltip' in properties { fields.clear(.tooltip) }
	if 'label.location' in properties { fields.clear(.location) }
	return fields
}

pub fn (f HintFields) deferred() bool {
	return f.has(.parts) && f != complete_hint
}

pub const complete_hint = HintFields.parts | .tooltip | .location

pub struct HintPart {
pub:
	value    string @[required]
	location ?Location
}

pub struct Hint[L] {
pub:
	position      Position @[required]
	kind          int      @[required]
	padding_right bool     @[json: 'paddingRight']
pub mut:
	label   L @[required]
	tooltip ?MarkupContent
	data    ?FileAnchor
}

pub type InlayHint = Hint[string]

pub fn InlayHint.at(hint Inlay, position Position) InlayHint {
	parameter := hint is ParameterHint
	kind := if parameter { 2 } else { 1 }
	label := if parameter { hint.label + ':' } else { ': ' + hint.label }
	return InlayHint{position, kind, parameter, label, none, none}
}

pub type LinkedHint = Hint[[1]HintPart]

pub fn (h LinkedHint) accepts(current LinkedHint) bool {
	if h.kind != current.kind { return false }
	if h.padding_right != current.padding_right { return false }
	prior, part := h.label[0], current.label[0]
	if prior.value != part.value { return false }
	location := prior.location
	if location != none && location != part.location { return false }
	return h.tooltip == none || h.tooltip == current.tooltip
}

pub struct HintFormat {
mut:
	docs map[&hir.Origin]MarkupContent
pub:
	project  &Project @[required]
	encoding Encoding
	markup   MarkupKind
	fields   HintFields
}

pub fn (mut f HintFormat) linked(hint Inlay, at Position,
	data ?FileAnchor) !LinkedHint {
	plain := InlayHint.at(hint, at)
	part := HintPart{ value: plain.label }
	mut item := LinkedHint{ ...plain, label: [part]! }
	symbol := hint.symbol() or { return item }
	if f.fields == .parts { return LinkedHint{ ...item, data: data } }
	decl := f.project.declared(symbol.owner.symbol()) or { return item }
	if f.fields.has(.location) {
		span := hint.selection(decl.origin) or { return item }
		range := decl.source.range(span, f.encoding)!
		location := Location{decl.source.view.uri, range}
		item.label[0] = HintPart{plain.label, location}
	}
	item.data = data
	if !f.fields.has(.tooltip) { return item }
	item.tooltip = f.docs[decl.origin] or {
		doc := f.markup.describe(decl.describe(.header), '')
		f.docs[decl.origin] = doc
		doc
	}
	return item
}
