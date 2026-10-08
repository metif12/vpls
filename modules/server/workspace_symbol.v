module server

import modules.analysis { SymbolQuery }
import modules.lsp { SymbolInformation }
import modules.rpc { Fault, Payload, Request, Response }
import modules.vfs { View }

fn (mut s Session) workspace_symbols(request Request) Response {
	fault := Fault{.invalid_params, 'expected workspace symbol query'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	params := payload.decode[lsp.WorkspaceSymbolParams]() or {
		return Response.failure(request.id, fault)
	}
	query := SymbolQuery.new(params.query)
	items := s.workspace_matches(query) or {
		return Response.failure(request.id, err)
	}
	return Response.success(request.id, items)
}

fn (mut s Session) workspace_matches(query SymbolQuery) ![]SymbolInformation {
	ids := if s.documents.semantics.modules.modules.len > 0 {
		s.documents.semantics.modules.owners.keys()
	} else {
		s.documents.store.open_files()
	}
	mut views := []View{cap: ids.len}
	for id in ids {
		views << s.documents.project_view(id)!
	}
	if views.len > 1 { views.sort(a.uri < b.uri) }
	mut items := []SymbolInformation{}
	for view in views {
		rows := s.documents.symbol_rows(view)!
		report := SymbolReport{
			text:     view.text
			uri:      view.uri
			rows:     rows
			options:  s.symbols.workspace
			encoding: s.documents.encoding
		}
		report.search(query, mut items)!
	}
	return items
}

fn (r SymbolReport) search(query SymbolQuery, mut items []SymbolInformation) ! {
	if r.options.is_empty() {
		return
	}
	for index, row in r.rows {
		if !query.matches(row.name) {
			continue
		}
		items << r.symbol[SymbolInformation](index)!
	}
}
