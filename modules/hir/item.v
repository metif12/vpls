module hir

import modules.ast {
	BuildImport,
	DeclarationKind,
	Children,
	GenericParameter,
	Passing,
	ImportPath,
	RunMode,
	StaticMethod,
}
import modules.lexer { Identifier }
import modules.syntax { Element, Kind, Tree, Walk }
import modules.sequence { SortedStrings, partition_point }

@[flag]
pub enum Modifiers as u16 {
	exported
	mutable
	payload
	conditional
	method
	scoped
	parameterized
	flag_enum
	options
	no_return
	incomplete
}

pub fn Modifiers.read(node Element) Modifiers {
	mut flags := Modifiers.zero()
	variant := node.kind == .sum_variant
	access := node.kind in [.member_section, .field_declaration]
	for child in node.children() {
		token := child.token
		if variant && token == .left_paren { flags.set(.payload) }
		local := access && token == .identifier && child.matches('module_mut')
		if token == .kw_mut || local { flags.set(.mutable) }
		if token == .kw_pub { flags.set(.exported) }
		if child.kind == .receiver { flags.set(.method) }
		if child.kind != .attribute_list { continue }
		if node.kind == .enum_declaration && child.has_attribute('flag') {
			flags.set(.flag_enum)
		}
		if node.kind == .struct_declaration && child.has_attribute('params') {
			flags.set(.options)
		}
		if child.has_attribute('noreturn') { flags.set(.no_return) }
		mut walk := child.walk()
		if walk.seek(.attribute_condition) != none { flags.set(.conditional) }
	}
	proof := flags.has(.method) || node.kind == .interface_method
	checked := proof || node.kind == .interface_declaration
	if checked && !node.has_complete_header() { flags.set(.incomplete) }
	return flags
}

pub enum DeclarationRole as u8 {
	ordinary
	contract
	program
	test
}

pub fn DeclarationRole.entry(mode RunMode) DeclarationRole {
	return match mode {
		.program { DeclarationRole.program }
		.test { .test }
	}
}

pub fn DeclarationRole.of(node Element, name string, direct bool) DeclarationRole {
	if node.kind in [.interface_declaration, .interface_method] {
		return .contract
	}
	if !direct || node.kind != .function_declaration { return .ordinary }
	role := match true {
		name == 'main' { DeclarationRole.program }
		name.starts_with('test_') { DeclarationRole.test }
		else { return .ordinary }
	}
	if !node.has_complete_header() { return .ordinary }
	if node.lookup(.generic_parameters) != none { return .ordinary }
	flags := Modifiers.read(node)
	if flags.has(.method) || flags.has(.conditional) { return .ordinary }
	params := node.lookup(.declaration_parameters) or { return .ordinary }
	if params.lookup(.parameter) != none || node.lookup(.block) == none {
		return .ordinary
	}
	form := ReturnForm.from(node)
	if form in [.fallible_void, .optional_void] {
		return if role == .test { role } else { .ordinary }
	}
	if form != .procedure { return .ordinary }
	if role == .test { return role }
	module_name := node.tree.root().module_name()
	if module_name in ['', 'main'] { return role }
	return .ordinary
}

type SharedItemFacts = &ItemFacts

type DeclarationType = &ConstantType | &TypeHint | &ResultTypes

pub struct Item {
	SharedItemFacts = empty_facts
	type_data       ?DeclarationType
pub:
	kind      Kind
	names     []string
	parent    int = -1
	modifiers Modifiers
}

pub fn (i &Item) typ[T]() ?&T {
	typ := i.type_data?
	if typ is &T { return typ }
	return none
}

pub fn (i &Item) formal_at(slot int) ?Formal {
	if slot < i.formals.len { return i.formals[slot] or { none } }
	if i.formals.len == 0 { return none }
	last := i.formals.last()
	return if last.passing == .variadic { last } else { none }
}

pub fn (a Item) == (other Item) bool {
	if a.kind != other.kind || a.parent != other.parent { return false }
	if a.modifiers != other.modifiers { return false }
	if a.names != other.names { return false }
	if a.type_data != other.type_data {
		if a.typ[TypeHint]() != other.typ[TypeHint]() { return false }
		if a.typ[ResultTypes]() != other.typ[ResultTypes]() { return false }
		constant := a.typ[ConstantType]()
		if constant != other.typ[ConstantType]() { return false }
	}
	left, right := a.SharedItemFacts, other.SharedItemFacts
	return voidptr(left) == voidptr(right) || *left == *right
}

pub fn (i &Item) is_template() bool {
	if i.kind != .function_declaration { return false }
	params := i.parameters or { return false }
	if params.names.len > 0 { return true }
	method := i.method or { return false }
	return method.kind == .parameterized
}

pub fn (i &Item) is_function() bool {
	kind := DeclarationKind.from(i.kind) or { return false }
	return kind in [.function, .method]
}

pub fn (i &Item) declaration_kind() ?DeclarationKind {
	kind := DeclarationKind.from(i.kind)?
	if kind == .function && i.modifiers.has(.method) { return .method }
	return kind
}

pub fn (i &Item) shares_namespace(other &Item) bool {
	if i.parent != other.parent { return false }
	left := i.method or { return other.method == none }
	right := other.method or { return false }
	return left.receiver.name == right.receiver.name
}

pub fn (i &Item) nominal_receiver() ?string {
	method := i.method?
	if method.receiver.shape.dereferenced().head() != .nominal { return none }
	return method.receiver.name
}

pub fn (i &Item) accepts_method_shape(method &Item) bool {
	if method.modifiers.has(.incomplete) { return false }
	if i.returns == .unverified || i.returns != method.returns { return false }
	if i.formals.len != method.formals.len { return false }
	passing := method.receiver_passing()
	return passing == .value || passing == i.receiver_passing()
}

fn (i &Item) receiver_passing() Passing {
	if receiver := i.method { return receiver.passing }
	return if i.modifiers.has(.mutable) { Passing.writable } else { .value }
}

pub fn (i &Item) module_local() bool {
	if i.kind == .global_binding { return false }
	return i.parent < 0 && !i.modifiers.has(.exported)
}

const empty_facts = &ItemFacts{}

@[heap]
struct ItemFacts {
pub:
	imported   ?&Import
	method     ?&MethodHint
	formals    []Formal
	returns    ReturnForm
	choices    ?&TypeArguments
	parameters ?&TypeParameters = ?&TypeParameters(empty_parameters)
}

fn (mut l Lowering) facts(node Element, flags Modifiers,
	direct ?StaticMethod, params DeclarationParameters) &ItemFacts {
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

pub struct Span {
pub:
	start int
	end   int
}

pub fn (s Span) < (other Span) bool {
	if s.start != other.start { return s.start < other.start }
	return s.end < other.end
}

pub fn (s Span) shift(offset int) Span {
	return Span{s.start + offset, s.end + offset}
}

pub fn (s Span) contains(other Span) bool {
	return s.start <= other.start && other.start < s.end && other.end <= s.end
}

pub fn (s Span) exact(tree &Tree, kind Kind) ?Element {
	mut walk := tree.root().children()
	for {
		node := walk.enclosing(s.start, s.end)?
		if node.kind == kind && node.start == s.start && node.end == s.end {
			return node
		}
	}
	return none
}

pub fn (s Span) text(content string) string {
	return content.substr_unsafe(s.start, s.end)
}

pub struct ParameterSite {
	Span
pub:
	name Span
}

pub struct SignatureSpan {
	Span
pub:
	with_members int
}

fn SignatureSpan.read(node Element) SignatureSpan {
	mut start := node.end
	mut last := node
	mut members := 0
	for child in node.children() {
		if child.kind == .member_list { members = child.trimmed_end() }
		if child.kind in [.block, .member_list] { break }
		if child.kind == .attribute_list { continue }
		if child.kind == .token && child.token.is_trivia() { continue }
		start = int_min(start, child.start)
		last = child
	}
	end := if start == node.end { node.start } else { last.trimmed_end() }
	header := Span{int_min(start, end), end}
	return SignatureSpan{header, int_max(end, members)}
}

@[noinit]
pub struct Origin {
	sites []Span @[required]
pub:
	name_count    int
	range         Span
	signature     SignatureSpan
	documentation Span
	formals       []ParameterSite
}

pub fn (o &Origin) mentions(source string, name string) bool {
	if name == '' { return true }
	text := o.range.text(source)
	at := Identifier.find(text, name, 0) or { return false }
	if o.name_count != 1 { return true }
	start := o.range.start + at
	if o.sites[0] != Span{start, start + name.len} { return true }
	return Identifier.find(text, name, at + name.len) != none
}

fn (o &Origin) selections(kind SymbolKind) []Span {
	return match kind {
		.declaration { o.sites[..o.name_count] }
		.parameter { o.sites[o.name_count..] }
		.local { []Span{} }
	}
}

pub fn (o &Origin) selection(kind SymbolKind, slot int) ?Span {
	return o.selections(kind)[slot] or { none }
}

@[heap; noinit]
pub struct Declarations {
pub:
	module_name       string
	items             []Item
	top_names         int
	imports_complete  bool = true
	imports           []&Import
	aliases           map[string][]int
	selected          map[string][]int
	templates         []int
	globals           []int
	container_methods []int
}

fn Declarations.from(name string, items []Item) SharedDeclarations {
	mut imports := []&Import{}
	mut selected := map[string][]int{}
	mut aliases := map[string][]int{}
	mut templates := []int{}
	mut globals := []int{}
	mut methods := []int{}
	mut complete := true
	mut names := 0
	for slot, item in items {
		flags := item.modifiers
		if flags.has(.scoped) { continue }
		if item.kind == .global_binding { globals << slot }
		if item.is_template() { templates << slot }
		if flags.has(.method) {
			if item.nominal_receiver() == none { methods << slot }
			continue
		}
		names += item.names.len
		if item.kind != .import_declaration { continue }
		if item.imported == none { complete = false }
		imported := item.imported or { continue }
		slot_id := imports.len
		imports << imported
		aliases[imported.alias] << slot_id
		for symbol in imported.symbols { selected[symbol] << slot_id }
		complete = complete && imported.complete
	}
	return &Declarations{
		module_name:       name.clone()
		items:             items
		top_names:         names
		imports_complete:  complete
		imports:           imports
		selected:          selected
		aliases:           aliases
		templates:         templates
		globals:           globals
		container_methods: methods
	}
}

pub type SharedDeclarations = &Declarations

@[noinit]
pub struct Surface {
pub:
	SharedDeclarations = &Declarations{}
	origins            []Origin
}

pub fn (s &Surface) region_origin(slot int) ?&Origin {
	if slot < 0 || slot >= s.items.len { return none }
	if SurfaceNode.of(s.items[slot].kind) != .region { return none }
	return &s.origins[slot]
}

pub fn (s &Surface) region_node(id BodyId, mut walk Walk) ?Element {
	slot := int(id) - 1
	origin := s.region_origin(slot)?
	span := origin.range
	node := walk.at_offset(span.start, s.items[slot].kind)?
	return if node.end == span.end { node } else { none }
}

fn (s &Surface) first_at(offset int) int {
	before := fn (row Origin, at int) bool { return row.range.start < at }
	return partition_point(s.origins, offset, before)
}

pub fn Surface.lower(tree &Tree) Surface {
	element := tree.root()
	children := element.children()
	count := children.count_nodes()
	mut lowering := Lowering{
		items:   []Item{cap: count}
		origins: []Origin{cap: count}
		spans:   []Span{cap: count}
		labels:  []string{cap: count}
	}
	root := Scope{ parent: -1, walk: children }
	lowering.walk(root)
	name := element.module_name()
	return Surface{Declarations.from(name, lowering.items), lowering.origins}
}

pub fn (s &Surface) revise(before &Tree, after &Tree) Surface {
	if before.source == after.source { return *s }
	change := after.revision(before)
	start := s.first_at(change.start)
	mut lowering := Lowering{ start: start }
	lowering.walk(Scope{ parent: -1, walk: change.nodes })
	boundary := change.before
	mut stop := s.first_at(boundary + int(change.tail == none))
	aligned := start + lowering.items.len == stop
	past := s.origins.len
	missing := stop < past && s.origins[stop].range.end == boundary
	if change.tail != none && (!aligned || missing) {
		lowering.walk(Scope{ parent: -1, walk: change.tail })
		stop = past
	}
	items := lowering.revised(s.items, lowering.items, stop)
	shift := change.after - boundary
	if shift != 0 && stop < past {
		lowering.relocate(s.origins[stop..], shift)
		stop = past
	}
	origins := lowering.revised(s.origins, lowering.origins, stop)
	name := after.root().module_name()
	same_items := items.data == s.items.data && items.len == s.items.len
	if same_items && name == s.module_name {
		return Surface{s.SharedDeclarations, origins}
	}
	return Surface{Declarations.from(name, items), origins}
}

@[heap; noinit]
pub struct TypeParameters {
pub:
	names  []string
	bounds []?&TypeHint
}

fn (mut t TypeTemplates) parameters(node Element, mut origins []Span) ?&TypeParameters {
	list := node.lookup(.generic_parameters) or { return empty_parameters }
	for child in list.walk() {
		if child.kind in [.missing, .error] { return none }
	}
	mut names := []string{}
	mut declared := map[string]bool{}
	mut bounds := []?&TypeHint{}
	for parameter in Children.new[GenericParameter](list) {
		word := parameter.name
		name := Identifier.unescape(word.text())
		if name == '_' || name in declared { return none }
		if TypeClass.builtin(name) != none { return none }
		declared[name] = true
		slot := names.len
		names << name
		origins << Span{word.start, word.end}
		bound := parameter.bound or { continue }
		for bounds.len < slot { bounds << none }
		bounds << t.template(bound)?
	}
	if names.len == 0 { return empty_parameters }
	return &TypeParameters{names, bounds}
}

const empty_parameters = &TypeParameters{}

pub struct Import {
	BuildImport
pub:
	alias    string
	symbols  SortedStrings
	complete bool = true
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
		if child.kind != .token {
			complete = false
			continue
		}
		if !child.token.is_word() { continue }
		symbols << Identifier.unescape(child.text())
	}
	symbols.sort()
	return &Import{binding, alias, symbols, complete}
}
