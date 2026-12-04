module hir

import modules.ast { Name, RunMode, StaticMethod }
import modules.task { Control }
import modules.syntax { Element, Tree }

pub struct HeaderReference {
pub:
	index    &Index @[required]
	owner    ItemId @[required]
	range    Span   @[required]
	spelling string @[required]
}

@[noinit]
pub struct Runnables {
pub:
	sites []NameSite[RunMode]
}

const no_runnables = &Runnables{}

pub fn Runnables.read(tree &Tree, control Control) !&Runnables {
	mut sites := []NameSite[RunMode]{}
	nodes := tree.root().children()
	for i, node in nodes {
		if control.checkpoint(i) { return error('request cancelled') }
		header := DeclarationHeader{node}
		site := header.runnable() or { continue }
		sites << site
	}
	return if sites.len == 0 { no_runnables } else { &Runnables{sites} }
}

pub fn (r &Runnables) at(offset int, mode RunMode) ?Span {
	site := NameSite.at(r.sites, offset)?
	if site.id != mode || site.selection.start != offset { return none }
	return site.selection
}

@[noinit]
pub struct DeclarationHeader {
pub:
	syntax Element
}

fn (h DeclarationHeader) runnable() ?NameSite[RunMode] {
	node := h.syntax
	if node.kind != .function_declaration { return none }
	decl := node.lookup(.declaration_name)?
	mut parts := decl.children()
	name := parts.token()?
	mode := match true {
		name.matches('main') { RunMode.program }
		name.borrowed_text().starts_with('test_') { RunMode.test }
		else { return none }
	}
	if parts.token() != none || !node.has_complete_header() { return none }
	if mode == .program {
		module_name := Declarations.module_name(node.tree)
		if module_name !in ['', 'main'] { return none }
	}
	flags := Modifiers.read(node)
	if flags.has(.method) || flags.has(.conditional) { return none }
	if node.lookup(.generic_parameters) != none { return none }
	params := node.lookup(.declaration_parameters)?
	if params.lookup(.parameter) != none || node.lookup(.block) == none {
		return none
	}
	form := ReturnForm.from(node)
	fallible := form in [.fallible_void, .optional_void]
	if form != .procedure && !(mode == .test && fallible) { return none }
	return NameSite[RunMode]{mode, Span{name.start, name.end}}
}

@[noinit]
pub struct HeaderRefs {
pub:
	sites []NameSite[string]
}

pub type HeaderSource = DeclarationHeader | ast.Function | ast.TypeRef

pub fn (index &Index) header_refs(owner ItemId, tree &Tree) ?HeaderRefs {
	slot := index.slot(owner)?
	span := index.surface.origins[slot].range
	node := span.exact(tree, index.surface.items[slot].kind)?
	return HeaderRefs.lower(DeclarationHeader{node})
}

pub fn HeaderRefs.lower(view HeaderSource) HeaderRefs {
	root := view.syntax
	mut refs := HeaderSites{}
	if method := StaticMethod.cast(root) {
		refs.append(method.owner)
	}
	mut nodes := root.walk()
	if view !is ast.TypeRef { nodes.next() }
	for {
		node := nodes.next() or { break }
		if refs.visit(node) { continue }
		nodes.skip_children(node)
	}
	return HeaderRefs{refs}
}

type HeaderSites = []NameSite[string]

fn (mut r HeaderSites) append(node Element) {
	name := Name.spelling(node) or { return }
	last := name.last
	if !last.kind.is_word() { return }
	span := Span{last.start, last.end}
	r << NameSite[string]{name.borrowed_text(), span}
}

fn (mut r HeaderSites) visit(node Element) bool {
	if node.kind == .import_symbols {
		mut words := node.children()
		for {
			word := words.token() or { break }
			r.append(word)
		}
		return false
	}
	if node.kind in [.named_type, .qualified_type] {
		r.append(node)
		return false
	}
	return match node.kind {
		.struct_type, .union_type, .typeof_type { false }
		.import_spec, .receiver, .parameter, .implements_clause { true }
		.generic_parameter, .generic_parameters { true }
		.declaration_parameters, .parameter_list { true }
		.missing, .error { true }
		else { ast.TypeRef.cast(node) != none }
	}
}
