module server

import modules.lsp
import modules.rpc { Fault, Notification, Payload }
import modules.text { Encoding }
import modules.vfs { FileId, View }

type SyncHandler = fn (mut Documents, Payload) !

struct Documents {
mut:
	store     &vfs.Store
	encoding  Encoding = .utf16
	lost      map[string]i32
	analyses  map[FileId]?Analyzed
	semantics ProjectInputs
	tokens    TokenCache
	symbols   SymbolIndex
}

fn (d &Documents) view(uri string) !View {
	d.synchronized(uri)!
	id := d.store.id(uri) or {
		return Fault{.invalid_params, 'unknown document'}
	}
	return d.store.view(id) or { return Fault{.invalid_params, err.msg()} }
}

fn (d &Documents) synchronized(uri string) ! {
	if uri !in d.lost {
		return
	}
	return Fault{.content_modified, 'document needs full synchronization'}
}

fn (mut d Documents) synchronize(note Notification) ! {
	handler := match note.method {
		'textDocument/didOpen' { SyncHandler(Documents.open) }
		'textDocument/didChange' { SyncHandler(Documents.change) }
		'textDocument/didClose' { SyncHandler(Documents.close) }
		else { return }
	}
	payload := note.params or { return error('missing synchronization data') }
	return handler(mut d, payload)
}

fn (mut d Documents) open(payload Payload) ! {
	params := payload.decode[lsp.DidOpenParams]()!
	document := params.text_document
	version := document.version()!
	id := d.store.open(document.uri, version, document.text)!
	d.tokens.remove(id)
	d.lost.delete(document.uri)
}

fn (mut d Documents) close(payload Payload) ! {
	params := payload.decode[lsp.DidCloseParams]()!
	uri := params.text_document.uri
	d.store.close(uri)!
	d.lost.delete(uri)
	id := d.store.id(uri) or { return }
	d.tokens.remove(id)
	d.close_analysis(id)
}

fn (mut d Documents) change(payload Payload) ! {
	params := payload.decode[lsp.DidChangeParams]()!
	uri := params.text_document.uri
	id := d.store.id(uri) or { return error('unknown document') }
	view := d.store.view(id)!
	committed := view.version or { return error('document is not open') }
	observed := d.lost[uri] or { committed }
	defer {
		if uri in d.lost {
			d.forget(id)
		}
	}
	version := params.text_document.version() or {
		d.lost[uri] = observed
		return err
	}
	if version <= observed {
		return error('document version must increase')
	}
	edits := params.edits() or {
		d.lost[uri] = version
		return err
	}
	full := edits.len > 0 && edits[0].range == none
	if uri in d.lost && !full {
		d.lost[uri] = version
		return error('document needs full synchronization')
	}
	d.store.change(uri, version, edits, d.encoding) or {
		d.lost[uri] = version
		return err
	}
	d.lost.delete(uri)
	updated := d.store.view(id)!
	if voidptr(updated.text) != voidptr(view.text) {
		d.symbols.remove(id)
	}
}
