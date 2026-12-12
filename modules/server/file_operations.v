module server

import modules.lsp { RenameFilesParams, TextEdit, WorkspaceEdit }
import modules.project { EntryPaths, RenamePlan }
import modules.vfs { ChangedUris }
import modules.rpc { Fault, Payload }

fn (mut s Session) will_rename_files(request Call) !Payload {
	params := request.arguments[RenameFilesParams]()!
	moves := params.paths() or { return Fault{.invalid_params, err.msg()} }
	if !moves.affects_modules() { return Payload{} }
	mut d := &s.documents
	for id, _ in d.lost {
		if d.store.uri(id)!.starts_with('file:') { return lost_document }
	}
	input := d.workspace_inputs(d.store.open_uris())
	plan := d.workspace_source.rename_files(moves, input) or {
		return Fault{.request_failed, err.msg()}
	}
	return d.header_edit(plan, s.versioned_edits)
}

fn (mut d Documents) header_edit(plan RenamePlan, versioned bool) !Payload {
	if plan.len == 0 { return Payload{} }
	mut edit := WorkspaceEdit.new(versioned)
	mut uris := plan.keys()
	uris.sort()
	for uri in uris {
		d.files.poll(0)!
		change := plan[uri]
		id := d.store.find(uri, .loaded) or {
			d.store.set_disk(uri, change.original)!
		}
		view := d.project_view(id)!
		if view.text.content != change.original {
			return Fault{.content_modified, 'rename source has changed'}
		}
		document := d.target(view, .editor)!
		edits := TextEdit.replacements(view.text, change.edits, d.encoding)!
		edit.add(document, edits)
	}
	return Payload.from(edit)
}

fn Documents.paths[T](mut documents Documents, payload Payload) ! {
	params := payload.decode[T]()!
	mut entries := EntryPaths{ resolver: documents.workspace_source }
	uris := $if T is RenameFilesParams {
		moves := params.paths()!
		entries.renamed(moves)!
	} $else {
		params.files.map(entries.resolve_uri(it.uri)!)
	}
	if uris.len > 0 { documents.invalidate_paths(ChangedUris.from(uris)) }
}
