module analysis

import modules.text { ContentStamp }
import modules.ast { Children, DeclarationKind, ImportSummary, Name }
import modules.hir { Modifiers }
import modules.lexer { Identifier }
import modules.project { ExportPaths }
import modules.vfs { SourceFiles, UriFilter }
import modules.sequence { SortedStrings }
import modules.syntax { Element }
import modules.task { Control }

pub struct ExportSite {
pub:
	name string
	at   int
	kind DeclarationKind
}

pub struct ExportFile {
pub:
	uri     string @[required]
	imports &ImportSummary = ast.no_imports
	sites   []ExportSite
	stamp   ContentStamp
}

pub fn ExportFile.read(uri string, root Element) ExportFile {
	header := ImportSummary.read(root)
	private_file := ExportFile{ uri: uri, imports: header }
	if header.module_name == 'main' { return private_file }
	mut sites := []ExportSite{}
	for node in root.children() {
		kind := DeclarationKind.of(node) or { continue }
		if kind == .method { continue }
		flags := Modifiers.read(node)
		if !flags.has(.exported) { continue }
		if flags.has(.conditional) { continue }
		if !node.has_complete_header() { continue }
		for name in Children.new[Name](node) {
			if name.start != name.last.start { continue }
			word := Identifier.unescape(name.borrowed_text())
			if word in ['', '_'] { continue }
			sites << ExportSite{word.clone(), name.start, kind}
		}
	}
	if sites.len == 0 { return private_file }
	stamp := ContentStamp.new(root.tree.source)
	return ExportFile{uri, header, sites, stamp}
}

fn (f ExportFile) same_names(other ExportFile) bool {
	if f.sites.len != other.sites.len { return false }
	for i, site in f.sites {
		if site.name != other.sites[i].name { return false }
	}
	return true
}

pub struct ImportTarget {
pub:
	path string
	uri  string
}

pub struct Export {
	ExportSite
	ImportTarget
pub:
	stamp ContentStamp
}

pub fn (e Export) resolve(source Source, stamp ContentStamp) ?Declaration {
	if stamp != e.stamp { return none }
	decl := source.declaration_at(e.at)?
	if decl.name() != e.name { return none }
	if decl.item.declaration_kind()? != e.kind { return none }
	return decl
}

@[heap]
struct IndexedExports {
	ExportFile
mut:
	positions []int
}

struct ExportLocation {
	file &IndexedExports
	slot int
}

struct ExportName {
	lower string
mut:
	sites []ExportLocation
}

pub struct Exports {
mut:
	files SourceFiles[&IndexedExports]
	names map[string]&ExportName
	order SortedStrings
}

pub fn (x &Exports) header(uri string) ?&ImportSummary {
	file := x.files[uri] or { return none }
	return file.imports
}

pub fn (mut x Exports) retain(scope UriFilter) {
	for file in x.files.prune(scope) { x.unlink(file) }
}

pub fn (mut x Exports) remove(uri string) {
	file := x.files.take(uri) or { return }
	x.unlink(file)
}

fn (mut x Exports) unlink(file &IndexedExports) {
	for i, site in file.sites {
		mut group := x.names[site.name] or { panic('missing export name') }
		position := file.positions[i]
		last := group.sites.pop()
		if position < group.sites.len {
			group.sites[position] = last
			mut owner := last.file
			owner.positions[last.slot] = position
		}
		if group.sites.len > 0 { continue }
		x.names.delete(site.name)
		x.order.clear()
	}
}

pub fn (mut x Exports) include(file ExportFile) {
	if mut prior := x.files[file.uri] {
		if prior.same_names(file) {
			prior.ExportFile = file
			return
		}
		x.unlink(prior)
	}
	mut record := &IndexedExports{
		ExportFile: file
		positions:  []int{len: file.sites.len}
	}
	for slot, site in file.sites {
		name := site.name
		mut group := x.names[name] or {
			entry := &ExportName{ lower: name.to_lower_ascii() }
			x.names[name] = entry
			x.order.clear()
			entry
		}
		record.positions[slot] = group.sites.len
		group.sites << ExportLocation{record, slot}
	}
	x.files[file.uri] = record
}

fn (x &Exports) named(name string, paths ExportPaths) []Export {
	mut matches := []Export{}
	group := x.names[name] or { return matches }
	for location in group.sites {
		file := location.file
		uri := file.uri
		aliases := paths.files[uri] or { continue }
		site := file.sites[location.slot]
		for path in aliases {
			target := ImportTarget{path, uri}
			matches << Export{site, target, file.stamp}
		}
	}
	if matches.len < 2 { return matches }
	matches.sort(a.path < b.path)
	mut count := 0
	last := matches.len - 1
	for i, entry in matches {
		path := entry.path
		if i > 0 && matches[i - 1].path == path { continue }
		if i < last && matches[i + 1].path == path { continue }
		matches[count] = entry
		count++
	}
	matches.trim(count)
	return matches
}

pub fn (mut x Exports) search(pattern ExportPattern,
	paths ExportPaths) ExportMatches {
	mut matches := ExportMatches{ pattern: pattern, index: x, paths: paths }
	if pattern.mode == .exact {
		matches.prefix = [pattern.name]
		return matches
	}
	x.order.load_keys(x.names)
	matches.prefix = x.order.prefixed(pattern.name)
	fuzzy := pattern.fold || pattern.name.len >= 3
	if fuzzy && pattern.name != '' { matches.rest = x.order }
	return matches
}

pub enum NameMatch {
	exact
	suggest
}

pub struct ExportPattern {
	name string
	mode NameMatch
	fold bool
}

pub struct ExportMatches {
	pattern ExportPattern
	index   &Exports
	paths   ExportPaths
mut:
	prefix []string
	rest   []string
	cursor int
	group  []Export
	slot   int
}

fn (m ExportMatches) accepts(name string) bool {
	p := m.pattern
	if p.mode == .exact { return p.name == name }
	group := m.index.names[name] or { return false }
	value := if p.fold { group.lower } else { name }
	if p.name.len < 3 { return value.starts_with(p.name) }
	mut at := 0
	for byte in value {
		if byte != p.name[at] { continue }
		at++
		if at == p.name.len { return true }
	}
	return false
}

fn (mut m ExportMatches) name(control Control) ?string {
	if m.cursor < m.prefix.len {
		if control.checkpoint(m.cursor) { return none }
		m.cursor++
		return m.prefix[m.cursor - 1]
	}
	for m.cursor < m.prefix.len + m.rest.len {
		slot := m.cursor - m.prefix.len
		m.cursor++
		if control.checkpoint(slot) { return none }
		name := m.rest[slot]
		if name.starts_with(m.pattern.name) { continue }
		if m.accepts(name) { return name }
	}
	return none
}

pub fn (mut m ExportMatches) next(control Control) ?Export {
	for m.slot == m.group.len {
		name := m.name(control)?
		m.group = m.index.named(name, m.paths)
		m.slot = 0
	}
	m.slot++
	return m.group[m.slot - 1]
}

pub fn (m ExportMatches) find(name string, target ImportTarget) ?Export {
	if !m.accepts(name) { return none }
	for entry in m.index.named(name, m.paths) {
		if entry.ImportTarget == target { return entry }
	}
	return none
}
