module server

import modules.analysis { Project }
import modules.hir { Span }
import modules.lsp { TokenParams, TokenRangeParams, TokenDeltaParams }
import modules.rpc { Fault, Payload, Request, Response }
import modules.text { Range }
import modules.vfs { View }

struct TokenQuery {
	uri      string
	range    ?Range
	previous ?string
}

fn (mut s Session) semantic_tokens(request Request) Response {
	fault := Fault{.invalid_params, 'expected semantic token parameters'}
	payload := request.params or {
		return Response.failure(request.id, fault)
	}
	query := TokenQuery.decode(request.method, payload) or {
		return Response.failure(request.id, fault)
	}
	report := s.token_report(query) or {
		return Response.failure(request.id, err)
	}
	return Response{request.id, report}
}

fn TokenQuery.decode(method string, payload Payload) !TokenQuery {
	if method == 'textDocument/semanticTokens/range' {
		params := payload.decode[TokenRangeParams]()!
		range := params.range.range()!
		return TokenQuery{ uri: params.text_document.uri, range: range }
	}
	if method == 'textDocument/semanticTokens/full/delta' {
		params := payload.decode[TokenDeltaParams]()!
		uri := params.text_document.uri
		return TokenQuery{uri, none, params.previous_result_id}
	}
	params := payload.decode[TokenParams]()!
	return TokenQuery{ uri: params.text_document.uri }
}

fn (mut s Session) token_report(query TokenQuery) !Payload {
	s.token_support(query)!
	view := s.documents.view(query.uri)!
	project := s.documents.project(view)!
	span := query.span(view, s.documents.encoding)!
	if query.range != none {
		data := s.token_data(project, view, span)!
		return Payload.from(lsp.SemanticTokens{ data: data })
	}
	previous := s.documents.tokens.entries[view.id] or { TokenMemo{} }
	report := s.full_tokens(project, view, span)!
	wanted := query.previous or { return Payload.from(report) }
	available := previous.report.result_id or { return Payload.from(report) }
	if wanted != available {
		return Payload.from(report)
	}
	id := report.result_id or { return Payload.from(report) }
	delta := lsp.TokenDelta.between(id, previous.report.data, report.data)
	return Payload.from(delta)
}

fn (s &Session) token_support(query TokenQuery) ! {
	provider := s.token_options.provider or {
		return Fault{.invalid_request, 'semantic tokens were not negotiated'}
	}
	if query.range != none && provider.range {
		return
	}
	full := provider.full or {
		return Fault{.invalid_request, 'semantic token request not supported'}
	}
	if query.range == none && (query.previous == none || full.delta) {
		return
	}
	return Fault{.invalid_request, 'semantic token request not supported'}
}

fn (q TokenQuery) span(view View, encoding text.Encoding) !Span {
	range := q.range or { return Span{0, view.text.content.len} }
	start := view.text.offset(range.start, encoding) or {
		return Fault{.invalid_params, err.msg()}
	}
	end := view.text.offset(range.end, encoding) or {
		return Fault{.invalid_params, err.msg()}
	}
	return Span{start, end}
}

fn (mut s Session) full_tokens(project &Project, view View,
	span Span) !lsp.SemanticTokens {
	if cached := s.documents.tokens.current(view.id, project.revision) {
		return cached
	}
	data := s.token_data(project, view, span)!
	if view.version == none {
		return lsp.SemanticTokens{ data: data }
	}
	return s.documents.tokens.store(view.id, project.revision, data)
}

fn (mut s Session) token_data(project &Project, view View, span Span) ![]u32 {
	parsed := s.documents.analyze(view)!
	highlights := project.highlights(view.id, parsed.file, span)!
	return s.token_options.encode(highlights, view.text, s.documents.encoding)
}
