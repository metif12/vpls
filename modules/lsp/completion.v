module lsp

import strings
import modules.rpc { Integer }
import modules.vfs { View }
import modules.hir { Candidate, CandidateKind }
import modules.analysis {
	CompletionSite,
	Completions,
	Declaration,
	ImportCandidate,
	ImportTarget,
}
import modules.text { Range }
import modules.lexer { Identifier }

pub struct CompletionCapabilities {
pub:
	item      CompletionItemCapabilities @[json: 'completionItem']
	item_kind ?ValueSet[int]             @[json: 'completionItemKind']
}

pub struct CompletionItemCapabilities {
pub:
	labels   bool           @[json: 'labelDetailsSupport']
	snippets bool           @[json: 'snippetSupport']
	formats  ?[]string      @[json: 'documentationFormat']
	resolve  ResolveSupport @[json: 'resolveSupport']
}

pub enum CompletionPhase {
	list
	resolve
}

pub struct CompletionOptions {
pub:
	auto_import   bool
	label_details bool
	snippets      bool
	kinds         ?[]int
	format        MarkupKind
	detail        CompletionPhase
	docs          CompletionPhase
}

fn (support ResolveSupport) phase(property string) CompletionPhase {
	if property in support.properties { return .resolve }
	return .list
}

pub fn (c CompletionCapabilities) options() CompletionOptions {
	item := c.item
	deferred := item.resolve.properties
	kinds := c.item_kind or { ValueSet[int]{} }
	return CompletionOptions{
		auto_import:   'additionalTextEdits' in deferred
		label_details: item.labels
		snippets:      item.snippets
		kinds:         kinds.value_set
		format:        MarkupKind.preferred(item.formats)
		detail:        item.resolve.phase('detail')
		docs:          item.resolve.phase('documentation')
	}
}

pub fn (c CompletionOptions) kind(kind CandidateKind) ?int {
	value := match kind {
		.module_name { 9 }
		.type_parameter { 25 }
		.structure { 22 }
		.interface_type { 8 }
		.enumeration { 13 }
		.type_name { 7 }
		.constant { 21 }
		.method { 2 }
		.function { 3 }
		.field { 5 }
		.enum_member { 20 }
		.variable { 6 }
	}
	values := c.kinds or { return value }
	return if value in values { value } else { none }
}

pub struct CompletionItemOptions {
pub:
	label_details bool = true @[json: 'labelDetailsSupport']
}

pub struct CompletionProvider {
pub:
	resolve_provider bool     = true       @[json: 'resolveProvider']
	triggers         []string = ['.']      @[json: 'triggerCharacters']
	item             CompletionItemOptions @[json: 'completionItem']
}

pub struct CompletionList {
pub mut:
	is_incomplete bool @[json: 'isIncomplete']
	items         []CompletionItem
}

pub struct CompletionItem {
pub:
	label       string
	kind        ?int
	sort_text   string @[json: 'sortText'; omitempty]
	filter_text string @[json: 'filterText'; omitempty]
pub mut:
	label_details      ?LabelDetails @[json: 'labelDetails']
	extra_edits        ?[]TextEdit   @[json: 'additionalTextEdits']
	detail             ?string
	documentation      ?MarkupContent
	insert_text_format ?int @[json: 'insertTextFormat']
	data               ?CompletionAnchor
	text_edit          TextEdit @[json: 'textEdit']
}

pub struct LabelDetails {
pub:
	description string
}

pub struct ImportAnchor {
	ImportTarget
pub:
	stamp string @[required]
}

pub struct CompletionAnchor {
pub:
	source      FileAnchor    @[required]
	offset      int           @[required]
	import_from ?ImportAnchor @[json: 'importFrom']
}

fn CompletionAnchor.at(view View, offset int,
	origin ?ImportAnchor) CompletionAnchor {
	file := FileAnchor{view.id, view.revision}
	return CompletionAnchor{file, offset, origin}
}

struct CompletionEntry {
	symbol   Candidate
	decl     ?Declaration
	spelling string
	origin   ?ImportAnchor
}

fn (entry CompletionEntry) item(c CompletionOptions, site CompletionSite,
	range Range) CompletionItem {
	name := entry.symbol.name
	mut label := Identifier.escape(name)
	mut order := name
	mut spelling := entry.spelling
	mut labels := ?LabelDetails(none)
	mut anchor := ?CompletionAnchor(none)
	if from := entry.origin {
		anchor = CompletionAnchor.at(site.view, site.offset, from)
		path := from.path
		order = '~' + name + ' ' + path
		if c.label_details {
			labels = LabelDetails{path}
		} else {
			label = '${label} (${path})'
		}
	} else if site.suffix == .field && entry.symbol.kind == .field {
		order = '0' + name
		spelling += ': '
	}
	insert := c.insertion(spelling, site, entry.decl)
	filter := if site.escaped { '@' + name } else { name }
	mut item := CompletionItem{
		label:              label
		data:               anchor
		label_details:      labels
		sort_text:          order
		filter_text:        filter
		kind:               c.kind(entry.symbol.kind)
		text_edit:          TextEdit{range, insert.text}
		insert_text_format: insert.format
	}
	decl := entry.decl or { return item }
	deferred := c.detail == .resolve || c.docs == .resolve
	if anchor == none && deferred {
		view, at := decl.source.view, decl.selection.start
		item.data = CompletionAnchor.at(view, at, none)
	}
	item.describe(decl, c, .list)
	return item
}

pub fn (c CompletionOptions) report(found Completions,
	range Range) CompletionList {
	mut items := []CompletionItem{cap: found.candidates.len}
	for symbol in found.candidates {
		name := Identifier.escape(symbol.name)
		decl := found.declaration(symbol)
		entry := CompletionEntry{symbol, decl, name, none}
		items << entry.item(c, found.CompletionSite, range)
	}
	return CompletionList{found.incomplete, items}
}

pub fn (c CompletionOptions) needs_header(offer ImportCandidate,
	site CompletionSite) bool {
	if c.detail == .list || c.docs == .list { return true }
	return site.suffix != .plain && offer.kind == .function
}

pub fn (c CompletionOptions) imported(site CompletionSite, range Range,
	offer ImportCandidate, decl ?Declaration) CompletionItem {
	symbol := Candidate.declared(offer.name, offer.kind, none)
	origin := ImportAnchor{offer.ImportTarget, offer.stamp}
	entry := CompletionEntry{symbol, decl, offer.spelling, origin}
	return entry.item(c, site, range)
}

pub struct Insertion {
pub:
	text   string
	format ?int
}

pub fn (c CompletionOptions) insertion(name string, site CompletionSite,
	declaration ?Declaration) Insertion {
	plain := Insertion{ text: name }
	if site.suffix == .plain { return plain }
	decl := declaration or { return plain }
	if !decl.item.is_function() { return plain }
	params := decl.origin.formals
	if !c.snippets {
		if params.len > 0 { return plain }
		return Insertion{ text: name + '()' }
	}
	mut snippet := strings.new_builder(name.len + params.len * 12 + 4)
	snippet.write_string(name)
	snippet.write_u8(`(`)
	signature := decl.origin.signature.text(decl.source.view.text.content)
	for slot, param in params {
		if slot > 0 { snippet.write_string(', ') }
		if decl.item.formals[slot].passing == .writable {
			snippet.write_string('mut ')
		}
		word := param.name.text(signature)
		label := if word in ['', '_'] { 'arg${slot + 1}' } else { word }
		snippet.write_string('\${${slot + 1}:${label}}')
	}
	snippet.write_string(')\$0')
	return Insertion{snippet.str(), 2}
}

pub fn (mut i CompletionItem) describe(decl analysis.Declaration,
	options CompletionOptions, phase CompletionPhase) {
	detail := options.detail == phase
	docs := options.docs == phase
	if !detail && !docs { return }
	description := decl.describe(.header)
	if detail { i.detail = description.signature }
	if docs { i.documentation = options.format.documentation(description) }
}

pub struct CompletionParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
	context       ?CompletionContext
}

pub struct CompletionContext {
	trigger   string  @[json: 'triggerKind'; raw; required]
	character ?string @[json: 'triggerCharacter']
}

pub fn (p CompletionParams) validate() ! {
	context := p.context or { return }
	kind := Integer.parse(context.trigger)!
	if kind < 1 || kind > 3 { return error('invalid completion trigger') }
	if kind != 2 { return }
	character := context.character or {
		return error('missing trigger character')
	}
	if character.runes().len != 1 {
		return error('expected one trigger character')
	}
}
