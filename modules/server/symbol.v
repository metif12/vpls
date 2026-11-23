module server

import strings
import modules.lexer { Lexed, Pattern }
import modules.vfs { View }
import modules.sequence { deduplicate }
import modules.analysis { Symbol }
import modules.lsp { SymbolDocument, SymbolInformation }
import modules.rpc { ArrayOutput, Payload, Request }
import modules.text

struct SymbolOptions {
mut:
	document  lsp.SymbolOptions
	workspace lsp.SymbolOptions
}

struct SymbolSearch {
	documents &Documents
	options   lsp.SymbolOptions
	query     Pattern
mut:
	lines text.LineIndex
	rows  []IndexedSymbol
	data  []u8
	names strings.Builder
}

fn (mut s SymbolSearch) write(row Symbol) ! {
	range := s.lines.range(row.start, row.end, s.documents.encoding)!
	kind := s.options.kind(row.kind)
	s.names.write_string(row.name)
	s.rows << IndexedSymbol{s.names.len, s.data.len}
	start, end := range.start, range.end
	detail := SymbolDetails{
		kind:       kind
		parent:     row.parent + 1
		line:       start.line
		column:     start.character
		end_line:   end.line
		end_column: end.character
	}
	detail.append(mut s.data)
}

fn (mut s SymbolSearch) summary(uri string, mut items ArrayOutput[SymbolInformation]) ! {
	query := &s.query
	mut catalog := &s.documents.symbols
	if cached := catalog.cached(uri, query) {
		cached.search(query, mut items)!
		return
	}
	source := s.documents.symbol_input(uri)!
	control := s.documents.files.Control
	start := Lexed.after_module(source.content)
	body := source.content.substr_unsafe(start, source.content.len)
	if !query.may_match_source(body, control)! {
		absent := SymbolMemo{ key: uri, excluded: query.text }
		catalog.publish(absent)
		return
	}
	mut files := s.documents.files
	s.lines.reset(source)
	files.disk_outline(uri, source, mut s)!
	labels := s.names.str()
	value := SymbolMemo{
		key:   uri
		rows:  s.rows
		data:  s.data
		names: labels
	}
	s.rows = []
	s.data = []
	control.check()!
	catalog.publish(value)
	value.search(query, mut items)!
}

fn (mut s Session) document_symbols(request Request) !Payload {
	params := request.arguments[lsp.DocumentSymbolParams]()!
	view := s.documents.view(params.text_document.uri)!
	rows := s.documents.files.symbols(view)!.items
	encoding := s.documents.encoding
	report := SymbolDocument{s.symbols.document, encoding, view, rows}
	return report.encode()
}

fn (mut s Session) workspace_symbols(request Request) !Payload {
	params := request.arguments[lsp.WorkspaceSymbolParams]()!
	query := Pattern.folded(params.query)
	if s.symbols.workspace.is_empty() {
		return Payload.from([]SymbolInformation{})
	}
	ids := s.documents.store.open_files()
	mut search := SymbolSearch{
		documents: &s.documents
		options:   s.symbols.workspace
		query:     query
	}
	control := s.documents.files.Control
	mut uris := s.documents.symbols.matching(query.fragments, control)!
	mut opened := map[string]View{}
	for id in ids {
		view := s.documents.project_view(id)!
		opened[view.uri] = view
		uris << view.uri
	}
	uris.sort()
	deduplicate(mut uris)
	encoding := s.documents.encoding
	mut items := ArrayOutput[SymbolInformation]{}
	for uri in uris {
		s.documents.files.check()!
		view := opened[uri] or {
			search.summary(uri, mut items)!
			continue
		}
		rows := s.documents.files.symbols(view)!.items
		report := SymbolDocument{search.options, encoding, view, rows}
		report.search(query, mut items)!
	}
	return items.finish()
}
