module hir

import modules.sequence { SortedStrings }
import modules.lexer { Identifier }
import modules.ast {
	Children,
	DeclarationKind,
	Function,
	ImportPath,
	Name,
	StaticMethod,
}
import modules.syntax { Element, Kind, Walk }

enum SurfaceNode {
	pruned
	container
	section
	auxiliary
	region
}

fn SurfaceNode.of(kind Kind) SurfaceNode {
	match kind {
		.block, .unparsed_body, .function_expression { return .pruned }
		.name, .declaration_name, .literal, .named_type, .qualified_type {
			return .pruned
		}
		.member_section { return .section }
		.import_declaration { return .region }
		.embedded_type, .comptime_for { return .auxiliary }
		else {}
	}
	return if DeclarationKind.from(kind) != none { .region } else { .container }
}

const public_member_owners = [
	Kind.enum_declaration,
	.interface_declaration,
	.sum_declaration,
]!

struct Scope {
mut:
	parent int
	flags  Modifiers
	walk   Walk
}

fn (mut s Scope) enter(node Element, role SurfaceNode, items []Item) ?Scope {
	if role == .pruned { return none }
	if role == .section {
		s.flags.clear(.exported | .mutable)
		s.flags |= Modifiers.read(node)
		if s.parent < 0 { return none }
		kind := items[s.parent].kind
		if kind in public_member_owners { s.flags.set(.exported) }
		return none
	}
	mut flags := s.flags
	kind := node.kind
	if kind in [.comptime_if, .comptime_for, .comptime_expression] {
		flags.set(.conditional)
	}
	match kind {
		.struct_type, .union_type { flags.set(.scoped) }
		.global_declaration { flags |= Modifiers.read(node) }
		else {}
	}
	return Scope{s.parent, flags, node.children()}
}

struct Parameters {
	generics ?&TypeParameters
	formals  []Formal
	sites    []ParameterSite
}

struct Lowering {
	start int
mut:
	branches   ast.ImportBranches
	templates  TypeTemplates
	items      []Item
	origins    []Origin
	spans      []Span
	labels     []string
	formals    []Formal
	parameters []ParameterSite
}

fn (mut l Lowering) walk(root Scope) {
	mut scopes := [root]
	for scopes.len > 0 {
		last := scopes.len - 1
		child := scopes[last].walk.node()
		if child == none { scopes.delete_last() }
		node := child or { continue }
		role := SurfaceNode.of(node.kind)
		mut next := scopes[last].enter(node, role, l.items) or { continue }
		if role in [.region, .auxiliary] { l.declare(node, mut next) }
		scopes << next
	}
}

fn (mut l Lowering) declare(node Element, mut scope Scope) {
	mut flags := scope.flags
	parent := scope.parent
	modifiers := Modifiers.read(node)
	access := modifiers.has(.exported) || modifiers.has(.mutable)
	if node.kind == .field_declaration && access {
		flags.clear(.exported | .mutable)
	}
	flags |= modifiers
	method := StaticMethod.cast(node)
	if method != none { flags.set(.method) }
	first := l.spans.len
	names := l.names(node, method)
	range := Span{node.start, node.end}
	start, end := node.documentation()
	docs := Span{start, end}
	signature := SignatureSpan.read(node)
	params := l.signature(node, signature.start)
	spans := l.spans
	origin := Origin{
		sites:         spans[first..]
		name_count:    names.len
		range:         range
		signature:     signature
		documentation: docs
		formals:       params.sites
	}
	facts := l.facts(node, flags, method, params)
	item := Item{
		SharedItemFacts: facts
		type_data:       l.templates.declaration(node)
		kind:            node.kind
		names:           names
		parent:          if parent < 0 { -1 } else { parent + l.start }
		modifiers:       flags
	}
	slot := l.origins.len
	l.items << item
	l.origins << origin
	if node.kind == .comptime_for {
		scope.flags = flags
		return
	}
	scope.parent = slot
	scope.flags = .scoped
	if node.kind in public_member_owners { scope.flags.set(.exported) }
}

fn (mut l Lowering) names(node Element, method ?StaticMethod) []string {
	first := l.labels.len
	direct := if static_method := method {
		?Element(static_method.name)
	} else {
		Name.embedded(node)
	}
	if name := direct {
		l.spans << Span{name.start, name.end}
		l.labels << name.text()
	} else {
		for name in ast.Children.new[Name](node) {
			if !name.syntax.has_complete_header() { continue }
			l.labels << name.text()
			l.spans << Span{name.start, name.last.end}
		}
	}
	return l.labels[first..]
}

fn (mut l Lowering) signature(node Element, base int) Parameters {
	first := l.spans.len
	generics := l.generics(node)
	if generics == none { l.spans.trim(first) }
	function := Function.cast(node) or {
		return Parameters{ generics: generics }
	}
	start := l.formals.len
	for param in function.parameters() { l.parameter(param, base) }
	formals, sites := l.formals, l.parameters
	return Parameters{generics, formals[start..], sites[start..]}
}

fn (mut l Lowering) parameter(parameter ast.Parameter, base int) {
	node := parameter.syntax
	group := parameter.group()
	typ := if t := group.typ { l.templates.template(t) } else { none }
	formal := Formal{typ, group.passing}
	whole := Span.trimmed(node).shift(-base)
	first := l.formals.len
	for child in node.children() {
		if child.kind != .parameter_name { continue }
		name := Span.trimmed(child).shift(-base)
		label := if group.arity == 1 { whole } else { name }
		l.parameters << ParameterSite{label, name}
		l.formals << formal
	}
	if first != l.formals.len { return }
	empty := Span{whole.start, whole.start}
	l.parameters << ParameterSite{whole, empty}
	l.formals << formal
}

fn (mut l Lowering) generics(node Element) ?&TypeParameters {
	list := node.lookup(.generic_parameters) or { return empty_parameters }
	for child in list.walk() {
		if child.kind in [.missing, .error] { return none }
	}
	mut names := []string{}
	mut declared := map[string]bool{}
	mut bounds := []?&TypeHint{}
	for parameter in Children.new[ast.GenericParameter](list) {
		word := parameter.name
		name := Identifier.unescape(word.text())
		if name == '_' || name in declared { return none }
		if TypeClass.builtin(name) != none { return none }
		declared[name] = true
		slot := names.len
		names << name
		l.spans << Span{word.start, word.end}
		bound := parameter.bound or { continue }
		for bounds.len < slot { bounds << none }
		bounds << l.templates.template(bound)?
	}
	if names.len == 0 { return empty_parameters }
	return &TypeParameters{names, bounds}
}

fn (mut l Lowering) facts(node Element, flags Modifiers,
	direct ?StaticMethod, params Parameters) &ItemFacts {
	if node.kind == .import_declaration {
		edge := l.imported(node, flags) or { return empty_facts }
		return &ItemFacts{ imported: edge }
	}
	method := if flags.has(.method) {
		MethodHint.lower(node, direct)
	} else {
		none
	}
	choices := TypeArguments.alternatives(node)
	contract := method != none || node.kind == .interface_method
	plain := !contract && choices == none
	generics := params.generics
	formals := params.formals
	generic := generics != ?&TypeParameters(empty_parameters)
	if plain && !generic && formals.len == 0 { return empty_facts }
	returns := if contract { ReturnForm.from(node) } else { .unverified }
	return &ItemFacts{none, method, formals, returns, choices, generics}
}

fn (mut l Lowering) imported(node Element, flags Modifiers) ?&Import {
	if flags.has(.scoped) || node.lookup(.missing) != none { return none }
	spec := node.lookup(.import_spec)?
	path := ImportPath.read(spec)?
	binding := l.branches.bind(path, flags.has(.conditional))
	alias := if named := spec.lookup(.import_alias) {
		mut tokens := named.after(.kw_as)?
		name := tokens.token()?
		if name.token != .identifier { return none }
		Identifier.unescape(name.text())
	} else {
		binding.path.all_after_last('.')
	}
	list := spec.lookup(.import_symbols) or {
		return &Import{ BuildImport: binding, alias: alias }
	}
	mut symbols := SortedStrings{}
	mut complete := true
	for child in list.children() {
		complete = complete && child.kind == .token
		if child.kind != .token || !child.token.is_word() { continue }
		symbols << Identifier.unescape(child.text())
	}
	symbols.sort()
	return &Import{binding, alias, symbols, complete}
}

fn (mut l Lowering) relocate(tail []Origin, offset int) {
	l.spans.ensure_cap(l.spans.len + tail.len)
	l.origins.ensure_cap(l.origins.len + tail.len)
	for row in tail {
		first := l.spans.len
		for site in row.sites { l.spans << site.shift(offset) }
		spans := l.spans
		l.origins << row.shifted(spans[first..], offset)
	}
}

fn (l &Lowering) revised[T](before []T, patch []T, stop int) []T {
	if before[l.start..stop] == patch { return before }
	if l.start == 0 && stop == before.len { return patch }
	size := before.len - stop + l.start + patch.len
	mut result := []T{cap: size}
	result << before[..l.start]
	result << patch
	result << before[stop..]
	return result
}
