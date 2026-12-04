module server

import modules.analysis { Project }
import modules.hir { Span }
import modules.lsp {
	TokenData,
	TokenParams,
	DocumentRangeParams,
	TokenDeltaParams,
}
import modules.rpc { Fault, Payload, Request }
import modules.vfs { View }

type TokenRequest = lsp.TokenDeltaParams | lsp.TokenParams | lsp.DocumentRangeParams

fn TokenRequest.decode(request Request) !TokenRequest {
	return match request.method {
		token_range_method { request.arguments[DocumentRangeParams]()! }
		token_delta_method { request.arguments[TokenDeltaParams]()! }
		else { request.arguments[TokenParams]()! }
	}
}

const token_range_method = 'textDocument/semanticTokens/range'

const token_delta_method = 'textDocument/semanticTokens/full/delta'

fn (mut s Session) token_report(request Call) !Payload {
	query := TokenRequest.decode(request.Request)!
	provider := s.token_options.provider or {
		return Fault{.invalid_request, 'semantic tokens were not negotiated'}
	}
	ranged := query is lsp.DocumentRangeParams
	if !ranged && provider.full == none {
		return Fault{.invalid_request, 'semantic tokens not supported'}
	}
	full := provider.full or { lsp.SemanticFull{} }
	supported := match query {
		lsp.DocumentRangeParams { provider.range }
		lsp.TokenDeltaParams { full.delta }
		lsp.TokenParams { true }
	}
	if !supported {
		return Fault{.invalid_request, 'semantic token request not supported'}
	}
	view := s.documents.view(query.text_document.uri)!
	span := if query is lsp.DocumentRangeParams {
		query.range.span(view.text, s.documents.encoding)!
	} else {
		Span{0, view.text.content.len}
	}
	project := s.documents.project(view)!
	s.refresh.observe(token_refresh, .document)
	if ranged {
		if span.start == 0 && span.end == view.text.content.len {
			return s.full_tokens(project, view)!.data.full(none)
		}
		data := s.token_data(project, view, span)!
		return data.full(none)
	}
	if query is lsp.TokenDeltaParams {
		prior := if entry := s.documents.tokens.entries[view.id] {
			entry.value
		} else {
			TokenReport{}
		}
		report := s.full_tokens(project, view)!
		return report.update(prior, query.previous_result_id)
	}
	report := s.full_tokens(project, view)!
	return report.data.full(report.result_id)
}

fn (mut s Session) full_tokens(project &Project, view View) !TokenReport {
	if cached := s.documents.tokens.current(view.id, project.revision) {
		return cached
	}
	data := s.token_data(project, view, Span{0, view.text.content.len})!
	if view.version == none {
		return TokenReport{ data: data }
	}
	return s.documents.tokens.store(view.id, project.revision, data)
}

fn (mut s Session) token_data(project &Project, view View, span Span) !TokenData {
	mut output := s.token_options.encoder(view.text, s.documents.encoding)
	project.highlights(view.id, span, mut output)!
	return output.finish()
}
