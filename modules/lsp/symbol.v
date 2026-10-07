module lsp

import modules.text { Range }
import json2
import strings
import math.bits

pub struct WorkspaceSymbolParams {
pub:
	query string @[required]
}

pub struct DocumentSymbolParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
}

pub struct SymbolCapabilities {
pub:
	hierarchical bool         @[json: 'hierarchicalDocumentSymbolSupport']
	symbol_kind  ?SymbolKinds @[json: 'symbolKind']
}

pub struct SymbolKinds {
pub:
	value_set ?[]int @[json: 'valueSet']
}

pub struct SymbolOptions {
	kinds u32 = (u32(1) << 18) - 1
pub:
	hierarchical bool
}

pub fn (c SymbolCapabilities) options() SymbolOptions {
	defaults := SymbolOptions{ hierarchical: c.hierarchical }
	kinds := c.symbol_kind or { return defaults }
	values := kinds.value_set or { return defaults }
	mut selected := u32(0)
	for value in values {
		valid := value >= 1 && value <= 26
		selected |= if valid { u32(1) << u32(value - 1) } else { 0 }
	}
	return SymbolOptions{selected, c.hierarchical}
}

pub fn (o SymbolOptions) kind(preferred int, fallback int) int {
	if o.kinds == 0 {
		return 0
	}
	mut selected := bits.trailing_zeros_32(o.kinds) + 1
	for kind in [fallback, preferred]! {
		valid := kind >= 1 && kind <= 26
		mask := if valid { u32(1) << u32(kind - 1) } else { 0 }
		selected = if o.kinds & mask != 0 { kind } else { selected }
	}
	return selected
}

pub fn (o SymbolOptions) is_empty() bool {
	return o.kinds == 0
}

pub struct DocumentSymbol {
pub:
	name            string
	kind            int
	range           Range
	selection_range Range @[json: 'selectionRange']
	parent          int = -1   @[skip]
}

pub struct DocumentSymbols {
pub:
	items []DocumentSymbol
}

struct SymbolEncoder {
mut:
	output  strings.Builder
	parents []int
}

pub fn (s DocumentSymbols) to_json() string {
	if s.items.len == 0 {
		return '[]'
	}
	mut encoder := SymbolEncoder{ output: strings.new_builder(256) }
	encoder.output.write_u8(`[`)
	last := s.items.len - 1
	for index in 0 .. last {
		parent := s.items[index + 1].parent
		encoder.write(index, s.items[index], parent)
	}
	encoder.write(last, s.items[last], -1)
	encoder.output.go_back(1)
	encoder.output.write_u8(`]`)
	return encoder.output.str()
}

fn (mut e SymbolEncoder) write(index int, item DocumentSymbol, parent int) {
	e.output.write_string(json2.encode(item))
	if parent == index {
		e.output.go_back(1)
		e.output.write_string(',"children":[')
		e.parents << index
		return
	}
	for e.parents.len > 0 && e.parents.last() != parent {
		e.output.write_string(']}')
		e.parents.delete_last()
	}
	e.output.write_u8(`,`)
}

pub struct Location {
pub:
	uri   string
	range Range
}

pub struct SymbolInformation {
pub:
	name           string
	kind           int
	location       Location
	container_name ?string @[json: 'containerName']
}
