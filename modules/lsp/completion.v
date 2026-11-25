module lsp

import modules.rpc { Integer }
import modules.hir { Candidate, CandidateKind }
import modules.analysis { Completions }
import modules.text { Range }
import modules.lexer { Kind }

pub struct CompletionCapabilities {
pub:
	item_kind ?ValueSet[int] @[json: 'completionItemKind']
}

pub fn (c CompletionCapabilities) kind(kind CandidateKind) ?int {
	value := match kind {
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
	kinds := c.item_kind or { return value }
	values := kinds.value_set or { return value }
	return if value in values { value } else { none }
}

pub struct CompletionProvider {
pub:
	resolve_provider bool             @[json: 'resolveProvider']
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
	sort_text   string   @[json: 'sortText']
	filter_text string   @[json: 'filterText']
	text_edit   TextEdit @[json: 'textEdit']
}

pub fn (c CompletionCapabilities) report(found Completions, range Range,
	escaped bool) CompletionList {
	mut items := []CompletionItem{cap: found.candidates.len}
	for candidate in found.candidates {
		items << c.item(candidate, range, escaped)
	}
	return CompletionList{found.incomplete, items}
}

fn (c CompletionCapabilities) item(candidate Candidate, range Range, escaped bool) CompletionItem {
	name := candidate.name
	keyword := Kind.word(name).is_keyword()
	spelling := if keyword || escaped { '@${name}' } else { name }
	label := if keyword { spelling } else { name }
	filter := if escaped { spelling } else { name }
	selected := c.kind(candidate.kind)
	replacement := TextEdit{range, label}
	return CompletionItem{label, selected, name, filter, replacement}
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
