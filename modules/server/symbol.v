module server

import modules.analysis
import modules.lsp { DocumentSymbol, Location, SymbolInformation }
import modules.rpc { Fault, Payload, Request, Response }
import modules.text { Encoding, Range, Snapshot }

struct SymbolOptions {
mut:
	document  lsp.SymbolOptions
	workspace lsp.SymbolOptions
}

fn (mut s Session) document_symbols(request Request) Response {
	fault := Fault{.invalid_params, 'expected document symbol parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[lsp.DocumentSymbolParams]() or {
		return Response.failure(request.id, fault)
	}
	view := s.documents.view(params.text_document.uri) or {
		return Response.failure(request.id, err)
	}
	rows := s.documents.symbol_rows(view) or {
		return Response.failure(request.id, err)
	}
	report := SymbolReport{
		text:     view.text
		uri:      view.uri
		rows:     rows
		options:  s.symbols.document
		encoding: s.documents.encoding
	}
	payload_result := report.encode() or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, payload_result}
}

struct SymbolReport {
	text     &Snapshot
	uri      string
	rows     []analysis.Symbol
	options  lsp.SymbolOptions
	encoding Encoding
}

fn (r SymbolReport) encode() !Payload {
	if r.options.hierarchical {
		items := r.symbols[DocumentSymbol]()!
		return Payload.from(lsp.DocumentSymbols{items})
	}
	items := r.symbols[SymbolInformation]()!
	return Payload.from(items)
}

fn (r SymbolReport) symbols[T]() ![]T {
	if r.options.is_empty() {
		return []T{}
	}
	symbols := r.rows
	mut items := []T{cap: symbols.len}
	for index in 0 .. symbols.len {
		items << r.symbol[T](index)!
	}
	return items
}

fn (r SymbolReport) symbol[T](index int) !T {
	symbol := r.rows[index]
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
	kind := r.options.kind(preferred, fallback)
	encoding := r.encoding
	start := r.text.position(symbol.start, encoding)!
	end := r.text.position(symbol.end, encoding)!
	range := Range{start, end}
	$if T is lsp.DocumentSymbol {
		selected := r.text.position(symbol.selection_start, encoding)!
		finish := r.text.position(symbol.selection_end, encoding)!
		selection := Range{selected, finish}
		return DocumentSymbol{
			name:            symbol.name
			kind:            kind
			range:           range
			selection_range: selection
			parent:          symbol.parent
		}
	} $else $if T is lsp.SymbolInformation {
		owner := symbol.parent
		name := if owner < 0 { ?string(none) } else { r.rows[owner].name }
		location := Location{r.uri, range}
		return SymbolInformation{symbol.name, kind, location, name}
	} $else {
		$compile_error('unsupported document symbol format')
	}
}
