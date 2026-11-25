module lsp

import modules.text { Encoding, Range }
import modules.rpc { ArrayOutput, Payload }
import math.bits
import modules.ast { DeclarationKind }
import modules.analysis { Project, Source, Symbol, TypeDeclaration }
import modules.lexer { Pattern }
import modules.vfs { View }

pub struct WorkspaceSymbolParams {
pub:
	query string @[required]
}

pub type DocumentSymbolParams = DocumentParams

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

struct SymbolPreference {
	declaration DeclarationKind
	preferred   u8
	fallback    u8
}

const symbol_preferences = [
	SymbolPreference{.function, 12, 12},
	SymbolPreference{.method, 6, 6},
	SymbolPreference{.structure, 23, 5},
	SymbolPreference{.union_type, 23, 5},
	SymbolPreference{.enumeration, 10, 10},
	SymbolPreference{.interface_type, 11, 11},
	SymbolPreference{.type_alias, 5, 5},
	SymbolPreference{.field, 8, 8},
	SymbolPreference{.enum_member, 22, 14},
	SymbolPreference{.constant, 14, 14},
	SymbolPreference{.global, 13, 13},
	SymbolPreference{.sum_type, 10, 10},
	SymbolPreference{.variant, 22, 14},
]!

const default_symbol_kinds = SymbolKinds.negotiate((u32(1) << 18) - 1)

fn SymbolKinds.negotiate(mask u32) SymbolKinds {
	mut codes := SymbolKinds{ len: symbol_preferences.len }
	if mask == 0 { return codes }
	first := u8(bits.trailing_zeros_32(mask) + 1)
	for option in symbol_preferences {
		codes[int(option.declaration)] = option.select(mask, first)
	}
	return codes
}

fn (p SymbolPreference) select(mask u32, first u8) u8 {
	if mask & (u32(1) << (p.preferred - 1)) != 0 { return p.preferred }
	if mask & (u32(1) << (p.fallback - 1)) != 0 { return p.fallback }
	return first
}

pub struct HierarchySymbol {
pub:
	name string @[required]
	kind int    @[required]
	uri  string @[required]
}

pub struct HierarchyItem {
	HierarchySymbol
pub:
	range     Range @[required]
	selection Range @[json: 'selectionRange'; required]
	data      string
}

pub fn HierarchyItem.from(decl TypeDeclaration, encoding Encoding,
	document string) !HierarchyItem {
	target := decl.target
	source := decl.source
	code := int(symbol_preferences[int(decl.kind)].preferred)
	header := HierarchySymbol{decl.name, code, source.view.uri}
	range := source.range(target.range, encoding)!
	selection := source.range(target.selection, encoding)!
	return HierarchyItem{header, range, selection, document}
}

pub fn (item HierarchyItem) resolve(project &Project, source Source,
	encoding Encoding) ?TypeDeclaration {
	view := source.view
	start := item.selection.start
	offset := view.text.offset(start, encoding) or { return none }
	decl := project.hierarchy_type(view.id, offset)?
	current := HierarchyItem.from(decl, encoding, item.data) or { return none }
	return if current == item { decl } else { none }
}

struct InputHierarchyItem {
	HierarchySymbol
	range     InputRange @[required]
	selection InputRange @[json: 'selectionRange'; required]
	data      ?string
}

pub struct HierarchyParams {
	item InputHierarchyItem @[required]
}

pub fn (params HierarchyParams) validated() !HierarchyItem {
	item := params.item
	range := item.range.range()!
	selection := item.selection.range()!
	anchor := item.data or { item.uri }
	return HierarchyItem{item.HierarchySymbol, range, selection, anchor}
}

pub struct SymbolInformation {
pub:
	name           string
	kind           int
	location       Location
	container_name ?string @[json: 'containerName']
}

pub struct SymbolDocument {
pub:
	options  SymbolOptions
	encoding Encoding
	view     View @[required]
	rows     []Symbol
}

pub fn (r &SymbolDocument) encode() !Payload {
	if r.options.is_empty() { return Payload.from([]SymbolInformation{}) }
	if r.options.hierarchical { return r.hierarchy() }
	mut items := ArrayOutput{}
	items.reserve[SymbolInformation](r.rows.len)
	for row in r.rows {
		items.write(r.information(row)!)
	}
	return items.finish()
}

fn (r &SymbolDocument) hierarchy() !Payload {
	mut tree := DocumentSymbols{}
	tree.items.reserve[DocumentSymbol](r.rows.len)
	for row in r.rows {
		range := r.view.text.range(row.start, row.end, r.encoding)!
		start, end := row.selection_start, row.selection_end
		selection := r.view.text.range(start, end, r.encoding)!
		kind := r.options.kind(row.kind)
		item := DocumentSymbol{row.name, kind, range, selection, row.parent}
		tree.write(item)
	}
	return tree.finish()
}

fn (r &SymbolDocument) information(row Symbol) !SymbolInformation {
	range := r.view.text.range(row.start, row.end, r.encoding)!
	location := Location{r.view.uri, range}
	parent := row.parent
	owner := if parent < 0 { ?string(none) } else { r.rows[parent].name }
	kind := r.options.kind(row.kind)
	return SymbolInformation{row.name, kind, location, owner}
}

pub fn (r &SymbolDocument) search(query &Pattern, mut items ArrayOutput) ! {
	for row in r.rows {
		if !query.contains(row.name) { continue }
		items.write(r.information(row)!)
	}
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
