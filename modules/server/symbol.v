module server

import modules.analysis
import modules.lsp { DocumentSymbol, DocumentSymbols, Location, SymbolInformation }
import modules.rpc { Fault, Payload, Request, Response }
import modules.text { Range }

fn (mut s Session) document_symbols(request Request) Response {
	fault := Fault{.invalid_params, 'expected document symbol parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[lsp.DocumentSymbolParams]() or {
		return Response.failure(request.id, fault)
	}
	analyzed := s.analysis(params.text_document.uri) or {
		return Response.failure(request.id, err)
	}
	report := s.symbol_report(analyzed.file, params.text_document.uri) or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, report}
}

fn (s &Session) symbol_report(file &analysis.File, uri string) !Payload {
	if s.symbol_options.hierarchical {
		items := s.symbols[DocumentSymbol](file, uri)!
		return Payload.from(DocumentSymbols{items})
	}
	items := s.symbols[SymbolInformation](file, uri)!
	return Payload.from(items)
}

fn (s &Session) symbols[T](file &analysis.File, uri string) ![]T {
	if s.symbol_options.is_empty() {
		return []T{}
	}
	symbols := file.symbols()
	mut items := []T{cap: symbols.len}
	for index in 0 .. symbols.len {
		items << s.symbol[T](file, symbols, index, uri)!
	}
	return items
}

fn (s &Session) symbol[T](file &analysis.File, rows []analysis.Symbol,
	index int, uri string) !T {
	symbol := rows[index]
	preferred, fallback := match symbol.kind {
		.function { 12, 12 }
		.method { 6, 6 }
		.structure, .union_type { 23, 5 }
		.enumeration { 10, 10 }
		.interface_type { 11, 11 }
		.type_alias { 5, 5 }
		.field { 8, 8 }
		.enum_member { 22, 14 }
		.constant { 14, 14 }
		.global { 13, 13 }
	}
	kind := s.symbol_options.kind(preferred, fallback)
	encoding := s.documents.encoding
	start := file.text.position(symbol.start, encoding)!
	end := file.text.position(symbol.end, encoding)!
	range := Range{start, end}
	$if T is lsp.DocumentSymbol {
		selected := file.text.position(symbol.selection_start, encoding)!
		finish := file.text.position(symbol.selection_end, encoding)!
		selection := Range{selected, finish}
		return DocumentSymbol{symbol.name, kind, range, selection, symbol.parent}
	} $else $if T is lsp.SymbolInformation {
		owner := symbol.parent
		name := if owner < 0 { ?string(none) } else { rows[owner].name }
		return SymbolInformation{symbol.name, kind, Location{uri, range}, name}
	} $else {
		$compile_error('unsupported document symbol format')
	}
}
