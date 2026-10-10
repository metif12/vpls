module server

import modules.analysis
import modules.vfs { FileId, View }

struct Analyzed {
	file      &analysis.File
	result_id string
}

fn (mut d Documents) analyze(view View) !Analyzed {
	mut revised := ?&analysis.File(none)
	if cached := d.analyses[view.id] {
		unchanged := voidptr(cached.file.text) == voidptr(view.text)
		if unchanged { return cached }
		revised = cached.file.revise(view.text)!
	}
	file := revised or { analysis.File.new(view.text)! }
	result_id := '${int(view.id)}:${view.revision}'
	result := Analyzed{file, result_id}
	if view.version != none {
		d.analyses[view.id] = result
	}
	return result
}

fn (mut d Documents) forget(id FileId) {
	d.symbols.remove(id)
	if id !in d.analyses {
		return
	}
	d.analyses[id] = none
	d.analyses.delete(id)
}

fn (mut s Session) analysis(uri string) !Analyzed {
	view := s.documents.view(uri)!
	return s.documents.analyze(view)
}
