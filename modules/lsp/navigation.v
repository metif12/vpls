module lsp

import modules.analysis { CallGroup, Declaration, Destination }
import modules.rpc { ArrayOutput, Payload }
import modules.task { Control }
import modules.text { Encoding, Range }
import modules.hir { OccurrenceKind }

pub struct PositionParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
}

pub struct DefinitionCapabilities {
pub:
	link_support bool @[json: 'linkSupport']
}

pub struct Location {
pub:
	uri   string
	range Range
}

pub fn (a Location) < (b Location) bool {
	if a.uri != b.uri { return a.uri < b.uri }
	if a.range.start != b.range.start { return a.range.start < b.range.start }
	return a.range.end < b.range.end
}

pub struct NavigationTarget {
	Destination
pub:
	encoding Encoding
	origin   Range
}

pub fn Location.at(hit NavigationTarget) !Location {
	selection := hit.source.range(hit.selection, hit.encoding)!
	return Location{hit.source.view.uri, selection}
}

pub struct LocationLink {
pub:
	origin_selection_range Range  @[json: 'originSelectionRange']
	target_uri             string @[json: 'targetUri']
	target_range           Range  @[json: 'targetRange']
	target_selection_range Range  @[json: 'targetSelectionRange']
}

pub fn (a LocationLink) < (b LocationLink) bool {
	left := Location{a.target_uri, a.target_selection_range}
	right := Location{b.target_uri, b.target_selection_range}
	return left < right
}

pub fn LocationLink.at(hit NavigationTarget) !LocationLink {
	selected := Location.at(hit)!
	range := hit.source.range(hit.range, hit.encoding)!
	return LocationLink{hit.origin, selected.uri, range, selected.range}
}

pub struct HierarchySymbol {
pub:
	name string @[required]
	kind int    @[required]
	uri  string @[required]
}

pub struct HierarchyEntry[R] {
	HierarchySymbol
pub:
	range     R @[required]
	selection R @[json: 'selectionRange'; required]
	data      ?string
	detail    ?string
}

pub type HierarchyItem = HierarchyEntry[text.Range]

pub struct HierarchyFormat {
pub:
	encoding Encoding
	anchor   string
	control  Control
}

pub fn (f HierarchyFormat) item(decl Declaration) !HierarchyItem {
	source := decl.source
	kind := decl.item.declaration_kind() or { return error('unknown symbol') }
	code := int(symbol_preferences[int(kind)].preferred)
	name := decl.item.names[decl.symbol.slot]
	symbol := HierarchySymbol{name, code, source.view.uri}
	range := source.range(decl.range, f.encoding)!
	selection := source.range(decl.selection, f.encoding)!
	detail := decl.origin.signature.text(source.view.text.content)
	return HierarchyItem{symbol, range, selection, f.anchor, detail}
}

pub fn (f HierarchyFormat) calls[T](groups []CallGroup) !Payload {
	mut items := ArrayOutput{}
	items.reserve[T](groups.len)
	for group in groups {
		item := f.item(group.function)!
		ranges := f.ranges(group)!
		items.write(T{item, ranges})
	}
	return items.finish()
}

fn (f HierarchyFormat) ranges(group CallGroup) ![]Range {
	mut ranges := []Range{cap: group.sites.len}
	mut cursor := group.document.cursor(f.encoding)
	for i, site in group.sites {
		if f.control.checkpoint(i) { return error('request cancelled') }
		ranges << cursor.range(site.start, site.end)!
	}
	return ranges
}

pub struct IncomingCall {
pub:
	from        HierarchyItem
	from_ranges []Range @[json: 'fromRanges']
}

pub struct OutgoingCall {
pub:
	to          HierarchyItem
	from_ranges []Range @[json: 'fromRanges']
}

pub struct HierarchyParams {
	item HierarchyEntry[InputRange] @[required]
}

pub fn (p HierarchyParams) validated() !HierarchyItem {
	i := p.item
	range := i.range.range()!
	selection := i.selection.range()!
	return HierarchyItem{i.HierarchySymbol, range, selection, i.data, i.detail}
}

pub struct DocumentLink {
pub:
	range  Range
	target string
}

pub struct DocumentHighlight {
pub:
	range text.Range
	kind  int = 1
}

pub fn DocumentHighlight.from(range Range, access OccurrenceKind) DocumentHighlight {
	kind := match access {
		.declaration { 1 }
		.reference, .call { 2 }
		.modification { 3 }
	}
	return DocumentHighlight{range, kind}
}

pub struct ReferenceContext {
pub:
	include_declaration bool @[json: 'includeDeclaration'; required]
}

pub struct ReferenceParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
	context       ReferenceContext   @[required]
}

pub struct RenameParams {
pub:
	text_document DocumentIdentifier @[json: 'textDocument'; required]
	position      InputPosition      @[required]
	new_name      string             @[json: 'newName'; required]
}

pub struct PrepareRenameResult {
pub:
	range       Range
	placeholder string
}

pub struct TextEdit {
pub:
	range    Range
	new_text string @[json: 'newText']
}

pub struct TextDocumentEdit {
pub:
	text_document DocumentVersion @[json: 'textDocument']
	edits         []TextEdit
}

pub struct WorkspaceEdit {
pub mut:
	documents []TextDocumentEdit @[json: 'documentChanges'; omitempty]
	changes   ?map[string][]TextEdit
}

pub fn WorkspaceEdit.new(versioned bool) WorkspaceEdit {
	if versioned { return WorkspaceEdit{} }
	return WorkspaceEdit{ changes: map[string][]TextEdit{} }
}

pub fn (mut w WorkspaceEdit) add(document DocumentVersion,
	edits []TextEdit) {
	if mut changes := w.changes {
		changes[document.uri] = edits
		return
	}
	w.documents << TextDocumentEdit{document, edits}
}

pub struct WorkspaceEditCapabilities {
pub:
	document_changes bool @[json: 'documentChanges']
}

pub struct RenameCapabilities {
pub:
	prepare_support bool @[json: 'prepareSupport']
}

pub struct RenameOptions {
pub:
	prepare_provider bool @[json: 'prepareProvider']
}
