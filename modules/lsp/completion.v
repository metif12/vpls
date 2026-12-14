module lsp

import strings
import modules.rpc { Integer, ArrayOutput, Payload }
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

pub struct CompletionItemCapabilities {
pub:
	labels   bool           @[json: 'labelDetailsSupport']
	snippets bool           @[json: 'snippetSupport']
	formats  ?[]string      @[json: 'documentationFormat']
	resolve  ResolveSupport @[json: 'resolveSupport']
}

pub struct CompletionCapabilities {
pub:
	item      CompletionItemCapabilities @[json: 'completionItem']
	item_kind ?ValueSet[int]             @[json: 'completionItemKind']
}

pub fn (c CompletionCapabilities) options() CompletionOptions {
	item := c.item
	deferred := item.resolve.properties
	kinds := c.item_kind or { ValueSet[int]{} }
	docs := 'documentation' in deferred
	return CompletionOptions{
		auto_import:   'additionalTextEdits' in deferred
		label_details: item.labels
		snippets:      item.snippets
		kinds:         kinds.value_set
		format:        MarkupKind.preferred(item.formats)
		detail:        if 'detail' in deferred { .resolve } else { .list }
		docs:          if docs { .resolve } else { .list }
	}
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

pub struct CompletionContext {
	trigger   string  @[json: 'triggerKind'; raw; required]
	character ?string @[json: 'triggerCharacter']
}

pub struct CompletionParams {
	PositionParams
pub:
	context ?CompletionContext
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

pub struct CompletionList {
pub:
	is_incomplete bool @[json: 'isIncomplete']
	items         []CompletionItem
}

pub struct CompletionReport {
pub mut:
	incomplete bool
	items      ArrayOutput
}

pub fn (mut r CompletionReport) finish() Payload {
	header := '{"isIncomplete":${r.incomplete},"items":'
	frame := rpc.Frame{header, '}'}
	return Payload.fragments(...frame.fragments(r.items.finish()))
}

pub struct LabelDetails {
pub:
	description string
}

pub struct ImportAnchor {
	ImportTarget
pub:
	stamp text.ContentStamp @[required]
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

pub fn (mut i CompletionItem) describe(decl analysis.Declaration,
	options CompletionOptions, phase CompletionPhase) {
	detail := options.detail == phase
	docs := options.docs == phase
	if !detail && !docs { return }
	description := decl.describe(.header)
	if detail { i.detail = description.signature }
	if docs { i.documentation = options.format.documentation(description) }
}

pub struct ItemEdit {
	TextEdit
pub:
	format ?int
}

pub struct CompletionFormat {
	CompletionOptions
	CompletionSite
pub:
	replace Range
}

fn (f &CompletionFormat) named(symbol Candidate) CompletionItem {
	name := symbol.name
	field := symbol.kind == .field
	mut filter := Identifier.unescape(name)
	if f.escaped { filter = '@' + filter }
	bare := field || (symbol.kind == .enum_member && !f.escaped)
	label := if bare { name } else { Identifier.escape(name) }
	key := field && f.suffix == .field
	spelling := if key { label + ': ' } else { label }
	return CompletionItem{
		label:       label
		kind:        f.kind(symbol.kind)
		sort_text:   if key { '0' + name } else { name }
		filter_text: filter
		text_edit:   TextEdit{f.replace, spelling}
	}
}

fn (f &CompletionFormat) bind(mut item CompletionItem, decl Declaration) {
	insert := f.edit(item.text_edit.new_text, decl)
	item.text_edit = insert.TextEdit
	item.insert_text_format = insert.format
	deferred := f.detail == .resolve || f.docs == .resolve
	if item.data == none && deferred {
		view := decl.source.view
		item.data = CompletionAnchor.at(view, decl.selection.start, none)
	}
	item.describe(decl, f.CompletionOptions, .list)
}

pub fn (f &CompletionFormat) report(found Completions) CompletionReport {
	mut items := ArrayOutput{}
	items.reserve[CompletionItem](found.candidates.len)
	for symbol in found.candidates {
		mut item := f.named(symbol)
		if decl := found.declaration(symbol) { f.bind(mut item, decl) }
		items.write(item)
	}
	return CompletionReport{found.incomplete, items}
}

pub fn (f &CompletionFormat) needs_header(offer ImportCandidate) bool {
	if f.detail == .list || f.docs == .list { return true }
	return f.suffix != .plain && offer.kind == .function
}

pub fn (f &CompletionFormat) imported(offer ImportCandidate,
	decl ?Declaration) CompletionItem {
	symbol := Candidate.declared(offer.name, offer.kind, none)
	base := f.named(symbol)
	path := offer.path
	mut label := base.label
	if !f.label_details { label += ' (${path})' }
	origin := ImportAnchor{offer.ImportTarget, offer.stamp}
	mut item := CompletionItem{
		...base
		label:     label
		sort_text: '~' + offer.name + ' ' + path
		text_edit: TextEdit{f.replace, offer.spelling}
		data:      CompletionAnchor.at(f.view, f.offset, origin)
	}
	if f.label_details { item.label_details = LabelDetails{path} }
	if decl != none { f.bind(mut item, decl) }
	return item
}

pub fn (f &CompletionFormat) edit(name string, decl Declaration) ItemEdit {
	plain := ItemEdit{TextEdit{f.replace, name}, none}
	if f.suffix == .plain { return plain }
	if !decl.item.is_function() { return plain }
	params := decl.origin.formals
	if !f.snippets {
		if params.len > 0 { return plain }
		return ItemEdit{TextEdit{f.replace, name + '()'}, none}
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
	return ItemEdit{TextEdit{f.replace, snippet.str()}, 2}
}
