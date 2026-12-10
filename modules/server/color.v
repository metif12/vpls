module server

import modules.analysis { ColorLiteral, ColorSelection }
import modules.lsp { ColorInformation, ColorPresentation, TextEdit }
import modules.rpc { ArrayOutput, Payload }
import modules.vfs { View }

fn (mut d Documents) colors(view View, target ?ColorSelection) ![]ColorLiteral {
	sites := d.files.colors(view, target)!
	if sites.constructors == 0 { return sites.items }
	mut project := d.project(view) or {
		d.files.poll(0)!
		return sites.items.filter(it.call == none)
	}
	return project.colors(view.id, sites)
}

fn (mut s Session) document_colors(request Call) !Payload {
	params := request.arguments[lsp.DocumentParams]()!
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	mut cursor := view.text.cursor(d.encoding)
	mut items := ArrayOutput{}
	for slot, site in d.colors(view, none)! {
		request.poll(slot)!
		range := cursor.range(site.selection.start, site.selection.end)!
		value := lsp.Color.from_bytes(site.value)
		items.write(ColorInformation{range, value})
	}
	return items.finish()
}

fn (mut s Session) color_presentation(request Call) !Payload {
	params := request.arguments[lsp.ColorPresentationParams]()!
	value := params.color.bytes()!
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	span := params.range.span(view.text, d.encoding)!
	target := ColorSelection{span, value[3]}
	sites := d.colors(view, target)!
	mut items := ArrayOutput{}
	site := sites[0] or { return items.finish() }
	range := view.text.range(span.start, span.end, d.encoding)!
	for label in site.presentations(value, view.text.content) {
		items.write(ColorPresentation{label, TextEdit{range, label}})
	}
	return items.finish()
}
