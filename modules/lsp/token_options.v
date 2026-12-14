module lsp

import json2
import strings
import modules.analysis { HighlightKind, HighlightModifiers }
import modules.text

const token_types = {
	HighlightKind.type_name: 'type'
	.structure:              'struct'
	.enumeration:            'enum'
	.interface_type:         'interface'
	.type_parameter:         'typeParameter'
	.parameter:              'parameter'
	.variable:               'variable'
	.property:               'property'
	.enum_member:            'enumMember'
	.function:               'function'
	.method:                 'method'
	.keyword:                'keyword'
	.comment:                'comment'
	.string_literal:         'string'
	.number:                 'number'
}

const token_modifiers = {
	HighlightModifiers.declaration: 'declaration'
	.readonly:                      'readonly'
	.mutable:                       'mutable'
	.global:                        'global'
	.modification:                  'modification'
}

pub struct SemanticCapabilities {
	requests  SemanticRequests @[required]
	types     []string         @[json: 'tokenTypes'; required]
	modifiers []string         @[json: 'tokenModifiers'; required]
	formats   []string         @[required]
}

pub fn (c SemanticCapabilities) options() !TokenOptions {
	raw := c.requests.full or { 'false' }
	full := match raw {
		'false' { ?SemanticFull(none) }
		'true' { SemanticFull{} }
		else { json2.decode_standard[SemanticFull](raw, strict: true)! }
	}
	ranged := c.requests.ranged()!
	if 'relative' !in c.formats || (full == none && !ranged) {
		return TokenOptions{}
	}
	mut types := []string{}
	count := int(HighlightKind.number) + 1
	mut mapping := []?u32{len: count, init: none}
	for kind, name in token_types {
		if name !in c.types {
			continue
		}
		mapping[int(kind)] = u32(types.len)
		types << name
	}
	mut modifiers := []string{}
	mut masks := []u32{len: 1 << token_modifiers.len}
	for flag, name in token_modifiers {
		if name !in c.modifiers { continue }
		masks[int(flag)] = u32(1) << modifiers.len
		modifiers << name
	}
	for bits in 1 .. masks.len {
		rest := bits & (bits - 1)
		masks[bits] = masks[rest] | masks[bits ^ rest]
	}
	legend := SemanticLegend{types, modifiers}
	provider := SemanticProvider{legend, full, ranged}
	return TokenOptions{mapping, masks, provider}
}

struct SemanticRequests {
	full  ?string @[raw]
	range ?string @[raw]
}

fn (r SemanticRequests) ranged() !bool {
	raw := r.range or { return false }
	if raw.starts_with('{') {
		json2.decode_standard[EmptyOptions](raw, strict: true)!
		return true
	}
	return json2.decode_standard[bool](raw, strict: true)
}

struct EmptyOptions {}

pub struct SemanticFull {
pub:
	delta bool
}

pub struct SemanticLegend {
pub:
	token_types     []string @[json: 'tokenTypes']
	token_modifiers []string @[json: 'tokenModifiers']
}

pub struct SemanticProvider {
pub:
	legend SemanticLegend
	full   ?SemanticFull
	range  bool
}

@[noinit]
pub struct TokenOptions {
	types []?u32
	masks []u32
pub:
	provider ?SemanticProvider
}

pub fn (o TokenOptions) encoder(cursor text.PositionCursor,
	bytes int) TokenEncoder {
	writer := TokenWriter{ buffer: strings.new_builder(bytes) }
	return TokenEncoder{writer, o, cursor, text.Position{}}
}
