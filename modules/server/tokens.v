module server

import modules.storage { CacheEntry }
import math { max }
import modules.hir { Span }
import modules.lsp { FileAnchor, TokenData }
import modules.rpc { Fault, Payload }
import modules.vfs { FileId }

struct TokenReport {
	FileAnchor
	result_id string
	data      TokenData
}

fn (r &TokenReport) cache_cost() uint {
	payload := r.data.text.len + r.result_id.len + 2
	return uint(payload) + sizeof(CacheEntry[TokenReport])
}

const range_tokens = TokenCache.serve[lsp.DocumentRangeParams]

const token_range_method = 'textDocument/semanticTokens/range'
const token_delta_method = 'textDocument/semanticTokens/full/delta'

struct TokenCache {
mut:
	entries map[FileId]&CacheEntry[TokenReport]
	cache   storage.Cache[TokenReport]
	budget  uint = 8 * 1024 * 1024
	clock   u64
}

fn (mut c TokenCache) remove(file FileId) {
	mut entry := c.entries[file] or { return }
	entry.remove()
	c.entries.delete(file)
}

fn (mut c TokenCache) evict(cost uint) {
	for c.cache.cost + cost > c.budget {
		entry := c.cache.oldest or { break }
		c.remove(entry.value.file)
	}
}

fn (mut c TokenCache) store(key FileAnchor, data TokenData) TokenReport {
	c.clock++
	report := TokenReport{key, c.clock.str(), data}
	c.remove(key.file)
	cost := report.cache_cost()
	if cost <= c.budget {
		c.evict(cost)
		c.entries[key.file] = c.cache.insert(report, .evictable)
	}
	return report
}

fn (mut c TokenCache) lookup(file FileId) ?TokenReport {
	mut entry := c.entries[file] or { return none }
	entry.touch()
	return entry.value
}

fn TokenCache.serve[T](mut session Session, request Call) !Payload {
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
	full := view.version != none && range == whole
	previous := if full { d.tokens.lookup(view.id) } else { none }
	revision := max(d.files.changed_at(view), project.declarations_at)
	report := if previous != none && previous.revision == revision {
		previous
	} else {
		options := session.token_options
		cursor := view.text.cursor(d.encoding)
		mut output := options.encoder(cursor, range.end - range.start)
		project.highlights(view.id, range, mut output)!
		data := output.finish()
		if !full { return data.full(none) }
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
