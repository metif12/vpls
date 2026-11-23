module lsp

import json2
import modules.analysis { HighlightKind }
import modules.text { Snapshot, Encoding }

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
	mut mapping := []int{len: int(HighlightKind.number) + 1, init: -1}
	for kind, name in token_types {
		if name !in c.types {
			continue
		}
		mapping[int(kind)] = types.len
		types << name
	}
	mut modifiers := []string{}
	mut masks := []u32{len: 2}
	for index, name in ['declaration', 'readonly'] {
		if name !in c.modifiers {
			continue
		}
		masks[index] = u32(1) << modifiers.len
		modifiers << name
	}
	legend := SemanticLegend{types, modifiers}
	provider := SemanticProvider{legend, full, ranged}
	return TokenOptions{mapping, masks[0], masks[1], provider}
}

struct SemanticRequests {
	full  ?string @[raw]
	range ?string @[raw]
}

struct EmptyOptions {}

fn (r SemanticRequests) ranged() !bool {
	raw := r.range or { return false }
	if raw.starts_with('{') {
		json2.decode_standard[EmptyOptions](raw, strict: true)!
		return true
	}
	return json2.decode_standard[bool](raw, strict: true)
}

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
	types       []int
	declaration u32
	readonly    u32
pub:
	provider ?SemanticProvider
}

pub fn (o TokenOptions) encoder(snapshot &Snapshot, encoding Encoding) TokenEncoder {
	cursor := snapshot.cursor(encoding)
	return TokenEncoder{ options: o, text: snapshot.content, cursor: cursor }
}
