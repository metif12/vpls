module server

import modules.analysis { File, Folding }
import modules.lsp {
	FoldingRange,
	DocumentParams,
	FileAnchor,
	SymbolDocument,
	SelectionRange,
	SelectionRangeParams,
	SelectionRanges,
}
import modules.rpc { ArrayOutput, Payload }

struct StructureReports {
	anchor ?FileAnchor
mut:
	symbols ?Payload
	folds   ?Payload
}

fn Session.structure[T](mut session Session, request Call) !Payload {
	params := request.arguments[DocumentParams]()!
	mut documents := &session.documents
	view := documents.view(params.text_document.uri)!
	request.poll(0)!
	anchor := FileAnchor{view.id, documents.files.changed_at(view)}
	if documents.structure.anchor != ?FileAnchor(anchor) {
		documents.structure = StructureReports{ anchor: anchor }
	}
	mut cached := &documents.structure
	$if T is lsp.FoldingRange {
		if report := cached.folds { return report }
		file := documents.files.parse(view, .file)!
		payload := session.folding_ranges(file)!
		if view.version != none { cached.folds = payload }
		return payload
	} $else {
		if report := cached.symbols { return report }
		rows := documents.files.symbols(view, .full)!.items
		cursor := view.text.cursor(documents.encoding)
		mut output := SymbolDocument{session.outline_options, rows, cursor}
		payload := output.encode(view.uri)!
		if view.version != none { cached.symbols = payload }
		return payload
	}
}

fn (mut s Session) analysis(uri string) !File {
	view := s.documents.view(uri)!
	return s.documents.files.parse(view, .file)
}

fn (s &Session) folding_ranges(file File) !Payload {
	limit := s.fold_options.limit
	mut output := ArrayOutput{}
	if limit == ?int(0) { return output.finish() }
	mut count := 0
	mut pending := FoldingRange{}
	for fold in file.folds()! {
		item := s.folding_range(file, fold)!
		if item.end_line <= item.start_line { continue }
		same := count > 0 && pending.start_line == item.start_line
		merge := same && s.fold_options.line_only
		if merge && item.end_line <= pending.end_line { continue }
		if !merge && limit == ?int(count) { break }
		if !merge && count > 0 { output.write(pending) }
		pending = item
		count += int(!merge)
	}
	if count > 0 { output.write(pending) }
	return output.finish()
}

fn (s &Session) folding_range(file &File, fold Folding) !FoldingRange {
	encoding := s.documents.encoding
	range := file.text.range(fold.start, fold.end, encoding)!
	start, end := range.start, range.end
	kind := s.fold_options.kind(fold.kind)
	lines := s.fold_options.line_only
	boundary := fold.kind == .region || end.character == 0
	keep_last := lines && (boundary || !fold.ends_line(file.text.content))
	start_column := if !lines { ?int(start.character) } else { none }
	end_column := if !lines { ?int(end.character) } else { none }
	return FoldingRange{
		start_line:      start.line
		end_line:        end.line - int(keep_last)
		start_character: start_column
		end_character:   end_column
		kind:            kind
	}
}

fn (mut s Session) selection_ranges(request Call) !Payload {
	params := request.arguments[SelectionRangeParams]()!
	file := s.analysis(params.text_document.uri)!
	encoding := s.documents.encoding
	mut offsets := []int{cap: params.positions.len}
	for point in params.positions {
		offsets << point.offset(file.text, encoding)!
	}
	selected := file.selections(offsets)!
	mut ranges := []SelectionRange{cap: selected.ranges.len}
	for item in selected.ranges {
		range := file.text.range(item.start, item.end, encoding)!
		ranges << SelectionRange{range, item.parent}
	}
	return Payload.from(SelectionRanges{ranges, selected.leaves})
}
