module server

import modules.analysis { ColorSelection }
import modules.lsp { ColorInformation, ColorPresentation, TextEdit }
import modules.rpc { ArrayOutput, Payload }
import modules.vfs { View }

type DocumentColors = []analysis.ColorLiteral

fn DocumentColors.read(mut d Documents, view View,
	target ?ColorSelection) !DocumentColors {
	sites := d.files.colors(view, target)!
	if sites.constructors == 0 { return sites.items }
	mut project := d.project(view) or {
		d.files.poll(0)!
		return sites.items.filter(it.call == none)
	}
	return sites.resolve(view.id, mut project)
}

fn DocumentColors.list(mut s Session, request Call) !Payload {
	params := request.arguments[lsp.DocumentParams]()!
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	mut cursor := view.text.cursor(d.encoding)
	mut items := ArrayOutput{}
	sites := DocumentColors.read(mut d, view, none)!
	items.reserve[ColorInformation](sites.len)
	for slot, site in sites {
		request.poll(slot)!
		range := cursor.range(site.selection.start, site.selection.end)!
		value := lsp.Color.from_bytes(site.value)
		items.write(ColorInformation{range, value})
	}
	return items.finish()
}

fn DocumentColors.present(mut s Session, request Call) !Payload {
	params := request.arguments[lsp.ColorPresentationParams]()!
	value := params.color.bytes()!
	mut d := &s.documents
	view := d.view(params.text_document.uri)!
	span := params.range.span(view.text, d.encoding)!
	target := ColorSelection{span, value[3]}
	sites := DocumentColors.read(mut d, view, target)!
	mut items := ArrayOutput{}
	site := sites[0] or { return items.finish() }
	range := view.text.range(span.start, span.end, d.encoding)!
	for label in site.presentations(value, view.text.content) {
		items.write(ColorPresentation{label, TextEdit{range, label}})
	}
	return items.finish()
}
