module analysis

import modules.text { Replacement }
import strings
import modules.ast { DeclarationKind, Selector }
import modules.hir { Import, Span, SymbolId }
import modules.lexer { Identifier }
import modules.resolve { Definition, ImportBinding, ImportSearch }
import modules.vfs { FileId }
import modules.sequence { sort_unique }
import modules.syntax { Element }

struct ImportRow {
	edge    &Import
	header  string
	line    Span
	movable bool
	named   bool
}

fn ImportRow.read(document Source, node Element) ?ImportRow {
	at := node.start
	index := document.index()
	owner := index.owner(Span{at, at})?
	edge := index.item(owner.item)?.imported?
	spec := node.lookup(.import_spec)?
	named := spec.lookup(.import_alias) != none
	mut header := 'import ' + edge.path
	if named { header += ' as ' + Identifier.escape(edge.alias) }

	snapshot := document.view.text
	source := snapshot.content
	last := node.trimmed_end()
	first := snapshot.line_containing(at)?
	end := snapshot.line_containing(last)?.end
	line := Span{first.start, end}
	prefix := source.substr_unsafe(first.start, at)
	suffix := source.substr_unsafe(last, end)
	content := line.text(source)
	commented := content.contains('//') || content.contains('/*')
	plain := !commented && node.lookup(.attribute_list) == none
	mut movable := plain && prefix.is_blank() && suffix.is_blank()
	if above := snapshot.line_containing(first.start - 1) {
		previous := source.substr_unsafe(above.start, above.end)
		doc := previous.trim_space()
		attached := doc.starts_with('//') || doc.ends_with('*/')
		movable = movable && !attached
	}
	return ImportRow{edge, header, line, movable, named}
}

type ImportChange = ImportRow | resolve.ImportBinding

pub struct ImportCandidate {
	Export
pub:
	spelling string
	change   ?ImportChange
}

pub struct ImportQuery {
	CompletionSite
	search  ImportSearch
	section ImportSection
pub:
	pattern ExportPattern
}

pub fn (q ImportQuery) candidate(entry Export) ?ImportCandidate {
	path := entry.path
	binding := q.search.binding(path, entry.name, entry.kind)?
	name := Identifier.escape(entry.name)
	qualified := if q.search.qualifier != '' {
		name
	} else {
		Identifier.escape(binding.alias) + '.' + name
	}
	for row in q.section.rows {
		if row.edge.path != path { continue }
		if row.named || !row.movable || !binding.selective {
			return ImportCandidate{entry, qualified, none}
		}
		if row.line.end > q.range.start { return none }
		return ImportCandidate{entry, name, ImportChange(row)}
	}
	if q.section.at >= q.range.start { return none }
	spelling := if binding.selective { name } else { qualified }
	return ImportCandidate{entry, spelling, ImportChange(binding)}
}

pub fn (q ImportQuery) edit(offer ImportCandidate) ?Replacement {
	change := offer.change?
	if change is ImportRow {
		mut names := change.edge.symbols.clone()
		names << offer.name
		sort_unique(mut names)
		size := change.line.end - change.line.start
		mut out := strings.new_builder(size)
		q.section.write(mut out, change.header, names)
		return Replacement{change.line.start, change.line.end, out.str()}
	}
	return q.section.insert(offer.Export, change as ImportBinding)
}

struct UnusedImports {
mut:
	pinned  map[string]bool
	aliases map[string]bool
	symbols map[string]bool
}

fn (u UnusedImports) order(mut headers []string) {
	mut start := 0
	for i, header in headers {
		if header !in u.pinned { continue }
		headers[start..i].sort()
		start = i + 1
	}
	headers[start..].sort()
}

struct ImportAnalysis {
	project &Project
	file    FileId
mut:
	effects map[FileId]bool
	pending []FileId
}

fn (a &ImportAnalysis) scan(rows []ImportRow, parsed &File) !UnusedImports {
	if !parsed.syntax.clean() { return UnusedImports{} }
	root := parsed.syntax.tree.root()
	project, file := a.project, a.file
	mut usage := UnusedImports{}
	for row in rows {
		usage.aliases[row.edge.alias] = true
		for name in row.edge.symbols { usage.symbols[name] = true }
	}
	siblings := project.world.file_ids(file)
	mut dotted := false
	mut walk := root.walk()
	control := project.world.control
	for step := 0; ; step++ {
		control.poll(step)!
		node := walk.next() or { break }
		if node.kind == .import_declaration {
			walk.skip_children(node)
			continue
		}
		opaque := node.kind in [.directive, .comptime_expression]
		if opaque { return UnusedImports{} }
		if !node.is_significant_token() { continue }
		member := dotted
		dotted = node.token == .dot
		if member || !node.token.is_word() { continue }
		name := Identifier.unescape(node.borrowed_text())
		qualifier := name in usage.aliases
		if !qualifier && name !in usage.symbols { continue }
		if link := project.definition(file, node.start) {
			owner := link.target.symbol.owner.file
			if owner in siblings { continue }
		}
		usage.symbols.delete(name)
		if !qualifier { continue }
		mut next := walk
		token := next.token() or { continue }
		if token.token == .dot { usage.aliases.delete(name) }
	}
	if usage.symbols.len > 0 { a.retain(root, mut usage)! }
	return usage
}

fn (a &ImportAnalysis) retain(root Element, mut usage UnusedImports) ! {
	project, file := a.project, a.file
	mut pending := map[string]SymbolId{}
	for name, _ in usage.symbols {
		target := project.world.lookup(file, name)
		if target !is Definition { continue }
		decl := target as Definition
		if decl.is_type() { pending[name] = decl.id }
	}
	mut walk := root.walk()
	control := project.world.control
	for step := 0; pending.len > 0; step++ {
		control.poll(step)!
		node := walk.node() or { break }
		word := if node.kind == .name {
			node
		} else {
			selector := Selector.cast(node) or { continue }
			selector.site
		}
		link := project.type_definition(file, word.start) or { continue }
		decl := project.declared(link.target.symbol) or { continue }
		name := decl.name()
		written := Identifier.unescape(word.borrowed_text())
		if written == name { continue }
		expected := pending[name] or { continue }
		if expected != decl.symbol { continue }
		usage.symbols.delete(name)
		pending.delete(name)
	}
}

fn (mut a ImportAnalysis) dependencies(file FileId) bool {
	source := a.project.source(file) or { return false }
	mut children := source.queries.syntax.tree.root().children()
	for {
		node := children.node() or { break }
		if node.kind == .module_declaration { continue }
		if node.kind == .import_declaration { continue }
		kind := DeclarationKind.of(node) or { return false }
		if kind.needs_initialization(node) { return false }
	}
	surface := source.index().surface
	if !surface.imports_complete { return false }
	for edge in surface.imports {
		target := a.project.world.import_file(file, edge.path)
		a.pending << target or { return false }
	}
	return true
}

fn (mut a ImportAnalysis) pinned(edge &Import) !bool {
	if edge.alias == '_' { return true }
	world := a.project.world
	first := world.import_file(a.file, edge.path) or { return true }
	if known := a.effects[first] { return known }
	a.pending.clear()
	a.pending << first
	mut seen := map[FileId]bool{}
	for a.pending.len > 0 {
		world.control.poll(0)!
		root := a.pending.pop()
		if root in seen { continue }
		seen[root] = true
		known := a.effects[root]
		if root in a.effects && !known { continue }
		files := world.file_ids(root)
		if !known && files.all(a.dependencies(it)) { continue }
		a.effects[first] = true
		a.effects[root] = true
		return true
	}
	for root, _ in seen { a.effects[root] = false }
	return false
}

struct ImportSection {
	source  string
	newline string
	at      int
	rows    []ImportRow
}

fn ImportSection.read(document Source) ?ImportSection {
	snapshot := document.view.text
	source := snapshot.content
	first := snapshot.line_containing(0)?
	eol := source.substr_unsafe(first.end, first.next)
	newline := if eol == '' { '\n' } else { eol }
	root := document.queries.syntax.tree.root()
	mut rows := []ImportRow{}
	mut at := 0
	for node in root.children() {
		if node.token in [.bom, .shebang] { at = node.end }
		imported := node.kind == .import_declaration
		if !imported && node.kind != .module_declaration { continue }
		if !node.has_complete_header() { return none }
		if imported { rows << ImportRow.read(document, node)? }
		at = node.line_end()
	}
	return ImportSection{source, newline, at, rows}
}

fn (s ImportSection) insert(entry Export,
	binding ImportBinding) Replacement {
	mut header := 'import ' + entry.path
	if binding.alias != entry.path.all_after_last('.') {
		header += ' as ' + Identifier.escape(binding.alias)
	}
	mut out := strings.new_builder(header.len + entry.name.len + 8)
	at := s.at
	start := at == 0 || s.source.substr_unsafe(0, at) == '\ufeff'
	if !start { out.write_string(s.newline) }
	names := if binding.selective { [entry.name] } else { []string{} }
	s.write(mut out, header, names)
	if start || (at < s.source.len && s.source[at] !in [`\r`, `\n`]) {
		out.write_string(s.newline)
	}
	return Replacement{at, at, out.str()}
}

fn (section ImportSection) edits(mut analysis ImportAnalysis,
	syntax_file &File) ![]Replacement {
	if section.rows.len == 0 { return [] }
	mut usage := analysis.scan(section.rows, syntax_file)!
	for row in section.rows {
		if analysis.pinned(row.edge)! { usage.pinned[row.header] = true }
	}
	mut edits := []Replacement{}
	mut start := 0
	rows := section.rows
	for i, row in rows {
		next := i + 1
		if next < rows.len && section.joins(row, rows[next]) { continue }
		group := rows[start..next]
		start = next
		if !row.movable { continue }
		if edit := section.organize(group, usage) { edits << edit }
	}
	return edits
}

fn (s ImportSection) organize(rows []ImportRow,
	usage UnusedImports) ?Replacement {
	mut groups := map[string][]string{}
	for row in rows {
		binding := row.edge.alias
		pinned := row.header in usage.pinned
		keep := pinned || binding !in usage.aliases
		names := row.edge.symbols.filter(it !in usage.symbols)
		if keep || names.len > 0 { groups[row.header] << names }
	}
	mut order := groups.keys()
	usage.order(mut order)
	first := rows.first().line.start
	mut end := rows.last().line.end
	mut out := strings.new_builder(end - first)
	for header in order {
		mut names := groups[header]
		sort_unique(mut names)
		if out.len > 0 { out.write_string(s.newline) }
		s.write(mut out, header, names)
	}
	replacement := out.str()
	tail := s.source.substr_unsafe(end, s.source.len)
	empty := replacement == '' && tail.starts_with(s.newline)
	if empty { end += s.newline.len }
	span := Span{first, end}
	if span.text(s.source) == replacement { return none }
	return Replacement{first, end, replacement}
}

fn (s ImportSection) joins(row ImportRow, next ImportRow) bool {
	if !row.movable || !next.movable { return false }
	gap := Span{row.line.end, next.line.start}
	return gap.text(s.source) in ['\r', '\n', '\r\n']
}

fn (s ImportSection) write(mut out strings.Builder,
	header string, names []string) {
	out.write_string(header)
	if names.len == 0 { return }
	words := names.map(Identifier.escape(it))
	mut width := header.len + 3 + 2 * words.len
	for word in words { width += word.len }
	wrapped := width > 80
	space := if wrapped { s.newline } else { ' ' }
	out.write_string2(' {', space)
	for i, word in words {
		if wrapped { out.write_u8(`\t`) }
		out.write_string(word)
		if wrapped || i + 1 < words.len { out.write_u8(`,`) }
		out.write_string(space)
	}
	out.write_u8(`}`)
}
