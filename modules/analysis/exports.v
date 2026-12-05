module analysis

import hash { sum64_string }
import modules.ast { Children, DeclarationKind, ImportSummary, Name }
import modules.hir { Modifiers }
import modules.lexer { Identifier }
import modules.project { ExportPaths }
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
	imports &ImportSummary = ast.no_imports
	sites   []ExportSite
	stamp   string
}

pub fn ExportFile.read(root Element) ExportFile {
	header := ImportSummary.read(root)
	private_file := ExportFile{ imports: header }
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
	stamp := sum64_string(root.tree.source, 0).hex()
	return ExportFile{header, sites, stamp}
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
	stamp string
}

pub fn (e Export) declaration(source Source) ?Declaration {
	content := source.view.text.content
	if sum64_string(content, 0).hex() != e.stamp { return none }
	decl := source.declaration_at(e.at)?
	if decl.name() != e.name { return none }
	if decl.item.declaration_kind()? != e.kind { return none }
	return decl
}

struct ExportLocation {
	uri  string
	slot int
}

struct ExportName {
	lower string
mut:
	sites []ExportLocation
}

pub struct Exports {
mut:
	files map[string]ExportFile
	names map[string]ExportName
	order SortedStrings
}

pub fn (x &Exports) header(uri string) ?&ImportSummary {
	file := x.files[uri] or { return none }
	return file.imports
}

pub fn (mut x Exports) retain[T](current ExportPaths, catalog T) {
	for uri, _ in x.files {
		if uri in current.files || catalog.includes(uri) { continue }
		x.remove(uri)
	}
}

pub fn (mut x Exports) remove(uri string) {
	file := x.files[uri] or { return }
	for site in file.sites {
		mut group := x.names[site.name] or { continue }
		group.sites = group.sites.filter(it.uri != uri)
		if group.sites.len > 0 {
			x.names[site.name] = group
			continue
		}
		x.names.delete(site.name)
		x.order.clear()
	}
	x.files.delete(uri)
}

pub fn (mut x Exports) include(uri string, file ExportFile) {
	if prior := x.files[uri] {
		if prior.same_names(file) {
			x.files[uri] = file
			return
		}
		x.remove(uri)
	}
	for slot, site in file.sites {
		name := site.name
		if name !in x.names {
			lower := name.to_lower_ascii()
			x.names[name] = ExportName{ lower: lower }
			x.order.clear()
		}
		x.names[name].sites << ExportLocation{uri, slot}
	}
	x.files[uri] = file
}

fn (x &Exports) named(name string, paths ExportPaths) []Export {
	mut matches := []Export{}
	for location in x.names[name].sites {
		uri := location.uri
		aliases := paths.files[uri] or { continue }
		file := x.files[uri] or { continue }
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

pub fn (mut x Exports) search(p ExportPattern,
	paths ExportPaths) ExportMatches {
	mut matches := ExportMatches{ pattern: p, index: x, paths: paths }
	if p.mode == .exact {
		matches.prefix = [p.name]
		return matches
	}
	if x.order.len != x.names.len {
		x.order = SortedStrings(x.names.keys())
		x.order.sort()
	}
	matches.prefix = x.order.prefixed(p.name)
	fuzzy := p.fold || p.name.len >= 3
	if fuzzy && p.name != '' { matches.rest = x.order }
	return matches
}

fn (m ExportMatches) accepts(name string) bool {
	p := m.pattern
	if p.mode == .exact { return p.name == name }
	value := if p.fold { m.index.names[name].lower } else { name }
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
