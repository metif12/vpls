module server

import math { max }
import modules.analysis { Project }
import modules.hir { Span }
import modules.lsp { FileAnchor, TokenData }
import modules.rpc { Fault, Payload }
import modules.vfs { View }

const token_range_method = 'textDocument/semanticTokens/range'
const token_delta_method = 'textDocument/semanticTokens/full/delta'

fn Session.tokens[T](mut session Session, request Call) !Payload {
	query := request.arguments[T]()!
	provider := session.token_options.provider or {
		return Fault{.invalid_request, 'semantic tokens were not negotiated'}
	}
	supported := $if T is lsp.DocumentRangeParams {
		provider.range
	} $else $if T is lsp.TokenDeltaParams {
		provider.full != none && provider.full.delta
	} $else {
		provider.full != none
	}
	if !supported {
		return Fault{.invalid_request, 'semantic token request not supported'}
	}
	mut d := &session.documents
	view := d.view(query.text_document.uri)!
	whole := Span{0, view.text.content.len}
	range := $if T is lsp.DocumentRangeParams {
		query.range.span(view.text, d.encoding)!
	} $else {
		whole
	}
	project := d.project(view)!
	session.refresh.observe(token_refresh, .document)
	if view.version == none || range != whole {
		return session.token_data(project, view, range)!.full(none)
	}
	previous := d.tokens.lookup(view.id)
	revision := max(d.files.changed_at(view), project.declarations_at)
	report := if previous != none && previous.revision == revision {
		previous
	} else {
		data := session.token_data(project, view, whole)!
		d.tokens.store(FileAnchor{view.id, revision}, data)
	}
	$if T is lsp.DocumentRangeParams {
		return report.data.full(none)
	} $else $if T is lsp.TokenDeltaParams {
		prior := previous or { return report.data.full(report.result_id) }
		if prior.result_id == query.previous_result_id {
			return report.data.delta(report.result_id, prior.data)
		}
	}
	return report.data.full(report.result_id)
}

fn (mut s Session) token_data(project &Project, view View, span Span) !TokenData {
	mut output := s.token_options.encoder(view.text, s.documents.encoding)
	project.highlights(view.id, span, mut output)!
	return output.finish()
}
