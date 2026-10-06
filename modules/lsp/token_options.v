module lsp

import json2
import modules.analysis { HighlightKind }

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

struct SemanticRequests {
	full  ?string @[raw]
	range ?string @[raw]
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

pub fn (c SemanticCapabilities) options() !TokenOptions {
	mode := c.requests.mode()!
	full := if mode == .disabled {
		?SemanticFull(none)
	} else {
		?SemanticFull(SemanticFull{ delta: mode == .delta })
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

enum TokenMode {
	disabled
	full
	delta
}

fn (r SemanticRequests) mode() !TokenMode {
	raw := r.full or { return .disabled }
	if raw == 'true' { return .full }
	if raw == 'false' { return .disabled }
	value := json2.decode[SemanticFull](raw, strict: true)!
	return if value.delta { .delta } else { .full }
}

fn (r SemanticRequests) ranged() !bool {
	raw := r.range or { return false }
	if raw == 'true' {
		return true
	}
	if raw == 'false' {
		return false
	}
	json2.decode[map[string]json2.Any](raw, strict: true)!
	return true
}
