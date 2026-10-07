module lsp

import modules.rpc { Integer }

pub struct CompletionCapabilities {
pub:
	item_kind ?CompletionKinds @[json: 'completionItemKind']
}

pub struct CompletionKinds {
pub:
	value_set ?[]int @[json: 'valueSet']
}

pub fn (c CompletionCapabilities) kind() ?int {
	kinds := c.item_kind or { return 6 }
	values := kinds.value_set or { return 6 }
	return if 6 in values { 6 } else { none }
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

pub struct CompletionProvider {
pub:
	resolve_provider bool @[json: 'resolveProvider']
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
