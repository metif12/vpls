module lsp

import strings
import modules.rpc { Integer }
import modules.hir { Candidate, CandidateKind }
import modules.analysis { Completions, Declaration }
import modules.text { Range }
import modules.lexer { Kind }

pub struct CompletionCapabilities {
pub:
	item      CompletionItemCapabilities @[json: 'completionItem']
	item_kind ?ValueSet[int]             @[json: 'completionItemKind']
}

pub struct CompletionItemCapabilities {
pub:
	snippets bool           @[json: 'snippetSupport']
	formats  ?[]string      @[json: 'documentationFormat']
	resolve  ResolveSupport @[json: 'resolveSupport']
}

pub enum CompletionPhase {
	list
	resolve
}

pub struct CompletionOptions {
	snippets bool
	kinds    ?[]int
	format   MarkupKind
	detail   CompletionPhase
	docs     CompletionPhase
}

pub fn (c CompletionCapabilities) options() CompletionOptions {
	item := c.item
	deferred := item.resolve.properties
	kinds := c.item_kind or { ValueSet[int]{} }
	return CompletionOptions{
		snippets: item.snippets
		kinds:    kinds.value_set
		format:   MarkupKind.preferred(item.formats)
		detail:   if 'detail' in deferred { .resolve } else { .list }
		docs:     if 'documentation' in deferred { .resolve } else { .list }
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

pub struct CompletionProvider {
pub:
	resolve_provider bool     = true  @[json: 'resolveProvider']
	triggers         []string = ['.'] @[json: 'triggerCharacters']
}

pub struct CompletionList {
pub:
	is_incomplete bool @[json: 'isIncomplete']
	items         []CompletionItem
}

pub struct CompletionItem {
pub:
	label       string
	kind        ?int
	sort_text   string @[json: 'sortText']
	filter_text string @[json: 'filterText']
pub mut:
	detail             ?string
	documentation      ?MarkupContent
	insert_text_format ?int @[json: 'insertTextFormat']
	data               ?CompletionAnchor
	text_edit          TextEdit @[json: 'textEdit']
}

pub struct CompletionAnchor {
pub:
	source  FileAnchor @[required]
	ordinal int        @[required]
	slot    int        @[required]
}

pub fn (c CompletionOptions) report(found Completions,
	range Range) CompletionList {
	mut items := []CompletionItem{cap: found.candidates.len}
	for candidate in found.candidates {
		items << c.candidate(candidate, found, range)
	}
	return CompletionList{found.incomplete, items}
}

fn (c CompletionOptions) candidate(candidate Candidate, found Completions,
	range Range) CompletionItem {
	name := candidate.name
	keyword := Kind.word(name).is_keyword()
	label := if keyword { '@${name}' } else { name }
	filter := if found.escaped { '@${name}' } else { name }
	mut item := CompletionItem{
		label:       label
		kind:        c.kind(candidate.kind)
		sort_text:   name
		filter_text: filter
		text_edit:   TextEdit{range, label}
	}
	decl := found.declaration(candidate) or { return item }
	item.describe(decl, c, .list)
	if found.append_call && decl.item.is_function() {
		item.insert_call(decl, c.snippets)
	}
	return item
}

fn (mut item CompletionItem) insert_call(decl Declaration, snippets bool) {
	params := decl.origin.formals
	name := item.label
	range := item.text_edit.range
	if !snippets {
		if params.len == 0 { item.text_edit = TextEdit{range, name + '()'} }
		return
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
	item.insert_text_format = 2
	item.text_edit = TextEdit{range, snippet.str()}
}

pub fn (mut i CompletionItem) describe(decl analysis.Declaration,
	options CompletionOptions, phase CompletionPhase) {
	detail := options.detail == phase
	docs := options.docs == phase
	if phase == .list && (!detail || !docs) {
		view := decl.source.view
		id := decl.symbol
		file := FileAnchor{view.id, view.revision}
		i.data = CompletionAnchor{file, id.owner.ordinal, id.slot}
	}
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
