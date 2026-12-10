module lsp

import modules.text { PositionCursor, Range }
import modules.rpc { ArrayOutput, Payload }
import math.bits
import modules.ast { DeclarationKind }
import modules.analysis { Symbol }

pub struct WorkspaceSymbolParams {
pub:
	query string @[required]
}

pub type DocumentSymbolParams = DocumentParams

pub struct WorkspaceSymbolCapabilities {
	SymbolCapabilities
pub:
	resolve ResolveSupport @[json: 'resolveSupport']
}

pub struct SymbolCapabilities {
pub:
	hierarchical bool           @[json: 'hierarchicalDocumentSymbolSupport']
	symbol_kind  ?ValueSet[int] @[json: 'symbolKind']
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
	return SymbolOptions{SymbolKinds.negotiate(selected), c.hierarchical}
}

pub struct SymbolOptions {
	kinds SymbolKinds = default_symbol_kinds
pub:
	hierarchical bool
}

pub fn (o SymbolOptions) kind(declaration DeclarationKind) int {
	return o.kinds[int(declaration)]
}

pub fn (o SymbolOptions) is_empty() bool {
	return o.kind(.function) == 0
}

type SymbolKinds = []u8

const symbol_choices = {
	DeclarationKind.function: [u8(12)]
	.method:                  [u8(6)]
	.structure:               [u8(23), 5]
	.union_type:              [u8(23), 5]
	.enumeration:             [u8(10)]
	.interface_type:          [u8(11)]
	.type_alias:              [u8(5)]
	.field:                   [u8(8)]
	.enum_member:             [u8(22), 14]
	.constant:                [u8(14)]
	.global:                  [u8(13)]
	.sum_type:                [u8(10)]
	.variant:                 [u8(22), 14]
}

const default_symbol_kinds = SymbolKinds.negotiate((u32(1) << 18) - 1)

fn SymbolKinds.negotiate(mask u32) SymbolKinds {
	mut codes := SymbolKinds{ len: symbol_choices.len }
	if mask == 0 { return codes }
	first := u8(bits.trailing_zeros_32(mask) + 1)
	for kind, choices in symbol_choices {
		codes[int(kind)] = first
		for code in choices {
			if mask & (u32(1) << (code - 1)) == 0 { continue }
			codes[int(kind)] = code
			break
		}
	}
	return codes
}

pub struct SymbolLabel {
pub:
	name           string  @[required]
	kind           int     @[required]
	container_name ?string @[json: 'containerName']
}

pub struct SymbolInformation {
	SymbolLabel
pub:
	location Location
}

pub struct SymbolAnchor {
pub:
	slot  int               @[required]
	stamp text.ContentStamp @[required]
}

pub struct SymbolLocation[R] {
pub:
	uri   string @[required]
	range ?R
}

pub struct WorkspaceSymbol[R] {
	SymbolLabel
pub:
	location SymbolLocation[R] @[required]
	data     ?SymbolAnchor
	tags     ?[]int
}

pub struct SymbolDocument {
pub:
	options SymbolOptions
	rows    []Symbol
pub mut:
	cursor PositionCursor @[required]
}

pub fn (mut r SymbolDocument) encode(uri string) !Payload {
	if r.options.is_empty() { return Payload.from([]SymbolInformation{}) }
	if r.options.hierarchical { return r.hierarchy() }
	mut items := ArrayOutput{}
	items.reserve[SymbolInformation](r.rows.len)
	for i in 0 .. r.rows.len {
		location := Location{uri, r.range_at(i)!}
		items.write(SymbolInformation{r.label(i), location})
	}
	return items.finish()
}

fn (mut r SymbolDocument) hierarchy() !Payload {
	mut tree := DocumentSymbols{}
	tree.items.reserve[DocumentSymbol](r.rows.len)
	mut names := r.cursor
	for row in r.rows {
		range := r.cursor.range_at(row.start, row.end)!
		start, end := row.selection.start, row.selection.end
		selection := names.range_at(start, end)!
		kind := r.options.kind(row.kind)
		item := DocumentSymbol{row.name, kind, range, selection, row.parent}
		tree.write(item)
	}
	return tree.finish()
}

@[inline]
pub fn (r &SymbolDocument) name(slot int) string {
	return r.rows[slot].name
}

pub fn (r &SymbolDocument) label(slot int) SymbolLabel {
	row := r.rows[slot]
	parent := row.parent
	owner := if parent < 0 { ?string(none) } else { r.rows[parent].name }
	return SymbolLabel{row.name, r.options.kind(row.kind), owner}
}

pub fn (mut r SymbolDocument) range_at(slot int) !Range {
	row := r.rows[slot]
	return r.cursor.range_at(row.start, row.end)
}

pub struct DocumentSymbol {
pub:
	name            string
	kind            int
	range           Range
	selection_range Range    @[json: 'selectionRange']
	parent          int = -1 @[skip]
}

pub struct DocumentSymbols {
mut:
	items   ArrayOutput
	parents []int
	count   int
}

pub fn (mut s DocumentSymbols) write(item DocumentSymbol) {
	mut buffer := &s.items.buffer
	if s.count == 0 {
		buffer.write_u8(`[`)
	} else if item.parent == s.count - 1 {
		buffer.go_back(1)
		buffer.write_string(',"children":[')
		s.parents << item.parent
	} else {
		s.close(item.parent)
		buffer.write_u8(`,`)
	}
	s.items.encode(item)
	s.count++
}

fn (mut s DocumentSymbols) close(parent int) {
	for s.parents.len > 0 {
		if s.parents.last() == parent { break }
		s.items.buffer.write_string(']}')
		s.parents.delete_last()
	}
}

pub fn (mut s DocumentSymbols) finish() Payload {
	s.close(-1)
	s.count = 0
	return s.items.finish()
}
