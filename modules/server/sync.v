module server

import modules.lsp
import modules.rpc { Fault, Notification }
import modules.text { Encoding }
import modules.vfs { FileId, View }

struct Documents {
mut:
	store    &vfs.Store
	encoding Encoding = .utf16
	lost     map[string]i32
	analyses map[FileId]?Analyzed
}

fn (d &Documents) view(uri string) !View {
	if uri in d.lost {
		return Fault{.content_modified, 'document requires full synchronization'}
	}
	id := d.store.id(uri) or { return error('unknown document') }
	return d.store.view(id)
}

fn (mut d Documents) synchronize(note Notification) ! {
	match note.method {
		'textDocument/didOpen' {
			payload := note.params or { return error('missing open parameters') }
			params := payload.decode[lsp.DidOpenParams]()!
			document := params.text_document
			version := document.version()!
			d.store.open(document.uri, version, document.text)!
			d.lost.delete(document.uri)
		}
		'textDocument/didChange' {
			payload := note.params or { return error('missing change parameters') }
			params := payload.decode[lsp.DidChangeParams]()!
			d.change(params)!
		}
		'textDocument/didClose' {
			payload := note.params or { return error('missing close parameters') }
			params := payload.decode[lsp.DidCloseParams]()!
			uri := params.text_document.uri
			d.store.close(uri)!
			d.lost.delete(uri)
			id := d.store.id(uri) or { return }
			d.forget(id)
		}
		else {}
	}
}

fn (mut d Documents) change(params lsp.DidChangeParams) ! {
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
		return error('document requires full synchronization')
	}
	d.store.change(uri, version, edits, d.encoding) or {
		d.lost[uri] = version
		return err
	}
	d.lost.delete(uri)
	updated := d.store.view(id)!
	if voidptr(updated.text) != voidptr(view.text) {
		d.forget(id)
	}
}
