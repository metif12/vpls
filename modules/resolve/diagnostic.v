module resolve

import modules.ast { ImportPath }
import modules.hir {
	BodyLowering,
	Compatibility,
	DeclarationHeader,
	HeaderRefs,
	ItemId,
	ReferenceId,
	Span,
	TypeCheck,
	ArgumentSlot,
}
import modules.vfs { FileId }
import modules.project { ResolvedModule }
import modules.syntax { Element, Tree }
import modules.lexer { Identifier }

pub enum DiagnosticCode {
	type_mismatch
	unknown_member
	unknown_export
	invalid_import
	unknown_function
	unknown_name
	unknown_type
	unknown_module
	argument_count
	not_callable
	shadowed_global
}

pub struct SemanticDiagnostic {
	Span
pub:
	code    DiagnosticCode
	message string
}

struct DiagnosticQuery {
	TypeLabels
mut:
	bodies   BodyLowering
	covered  hir.BodyRanges
	damaged  []Span
	bindings BindingBuffer
	issues   []SemanticDiagnostic
}

@[heap; noinit]
pub struct Diagnostics {
	declarations &DeclarationKey
	file         FileId
	tree         &Tree
pub:
	issues []SemanticDiagnostic
}

fn (d &Diagnostics) revise(tree &Tree) (Span, []SemanticDiagnostic) {
	change := tree.revision(d.tree)
	offset := change.after - change.before
	mut issues := []SemanticDiagnostic{cap: d.issues.len}
	for issue in d.issues {
		if issue.start < change.start { issues << issue }
		if issue.start < change.before { continue }
		range := issue.Span.shift(offset)
		issues << SemanticDiagnostic{range, issue.code, issue.message}
	}
	return Span{change.start, change.after}, issues
}

pub fn (world &World) diagnostics[T](file FileId, parsed &T,
	previous ?&Diagnostics) !&Diagnostics {
	world.control.poll(0)!
	key := world.facts.declarations
	tree := parsed.tree
	mut span := Span{0, tree.source.len}
	mut issues := []SemanticDiagnostic{}
	if prior := previous {
		same := voidptr(key) == voidptr(prior.declarations)
		ready := same && file == prior.file && parsed.clean()
		if ready && voidptr(tree) == voidptr(prior.tree) { return prior }
		if ready { span, issues = prior.revise(tree) }
	}
	labels := world.type_labels(file) or {
		return error('diagnostic source missing')
	}
	mut query := DiagnosticQuery{
		TypeLabels: labels
		bodies:     BodyLowering.checking(world.control)
		issues:     issues
	}
	for issue in parsed.lexical {
		query.damaged << Span{issue.start, issue.end}
	}
	for issue in parsed.diagnostics {
		query.damaged << Span{issue.start, issue.end}
	}
	query.damaged.sort(a.start > b.start)
	labels.index.walk(tree.root(), world.control, mut query, span)!
	query.issues.sort(a.start < b.start)
	return &Diagnostics{key, file, tree, query.issues}
}

fn (mut d DiagnosticQuery) visit(decl DeclarationHeader, owner ItemId) ! {
	node := decl.syntax
	if d.covered.covers(node.start) { return }
	for d.damaged.len > 0 {
		next := d.damaged.last()
		if next.start > node.end { break }
		if next.end >= node.start { return }
		d.damaged.delete_last()
	}
	item := d.index.item(owner) or { return }
	if item.modifiers.has(.conditional) { return }
	if issue := d.missing_module(node, item) {
		d.issues << issue
		return
	}
	context := TypeContext.from(d.index, owner)
	if context != none { d.header(decl, context) }
	body := d.bodies.body(node, owner) or { return }
	binder := d.bindings.binder(d.FileScope, body, context)
	d.check_global_shadows(body)!
	d.check(binder)!
	d.covered << body.range
}

fn (mut d DiagnosticQuery) check_global_shadows(body &hir.Body) ! {
	if body.local_sites.ordered.len == 0 { return }
	control := d.world.control
	globals := d.world.globals(d.module) or { return control.poll(0) }
	if globals.entries.len == 0 { return }
	for slot, site in body.local_sites.ordered {
		control.poll(slot)!
		local := body.local(site.id)
		if local.kind in [.capture, .contextual, .implicit] { continue }
		if local.kind in [.type_name, .type_parameter] { continue }
		if globals.resolve(local.name, .local) !is Definition { continue }
		message := 'variable `${local.name}` shadows a global variable'
		range := site.selection
		d.issues << SemanticDiagnostic{range, .shadowed_global, message}
	}
}

fn (mut d DiagnosticQuery) header(header DeclarationHeader,
	context TypeContext) {
	source := header.syntax.tree.source
	for site in HeaderRefs.lower(header).sites {
		target := d.world.header_binding(context, site.id) or { continue }
		if target is hir.SymbolId { continue }
		name := Identifier.unescape(site.selection.text(source))
		issue := target.diagnostic(name, site.selection) or { continue }
		d.issues << issue
	}
}

fn (d &DiagnosticQuery) missing_module(node Element,
	item &hir.Item) ?SemanticDiagnostic {
	edge := item.imported?
	if edge.guard != '' || !edge.complete { return none }
	module_id := d.module
	if edge.path in d.world.imports.bindings[module_id] { return none }
	if d.world.modules[module_id].path !is &ResolvedModule { return none }
	spec := node.lookup(.import_spec)?
	path := ImportPath.read(spec)?
	range := Span{path.start, path.last.end}
	message := 'module `${edge.path}` not found'
	return SemanticDiagnostic{range, .unknown_module, message}
}

fn (mut d DiagnosticQuery) check(binder BodyBinder) ! {
	body := binder.body
	for id in body.uses() {
		d.world.control.poll(id.index)!
		issue := binder.issue(id) or { continue }
		d.issues << issue
	}
	for slot, check in d.bodies.checks {
		d.world.control.poll(slot)!
		issue := d.assignment(binder, check) or { continue }
		d.issues << issue
	}
}

fn (mut d DiagnosticQuery) assignment(binder &BodyBinder,
	check TypeCheck) ?SemanticDiagnostic {
	expected := binder.expected_type(check.expected)?
	actual := binder.instance(check.actual)?
	hint := check.expected
	direct := hint.source is ArgumentSlot && hint.elements == 0
	mode := if direct { AssignmentMode.argument } else { .value }
	pair := TypePair{expected, actual}
	if pair.assign(binder.world, mode) != .mismatch { return none }
	want := d.format(expected)?
	got := d.format(actual)?
	message := 'expected `${want}`, got `${got}`'
	return SemanticDiagnostic{check.range, .type_mismatch, message}
}

fn (missing MissingName) diagnostic(name string, range Span) SemanticDiagnostic {
	code, noun := match missing {
		.value { DiagnosticCode.unknown_name, 'name' }
		.type_name { DiagnosticCode.unknown_type, 'type' }
		.function { DiagnosticCode.unknown_function, 'function' }
	}
	return SemanticDiagnostic{range, code, 'unknown ${noun} `${name}`'}
}

fn (target ReferenceTarget) diagnostic(name string,
	range Span) ?SemanticDiagnostic {
	match target {
		MissingName { return target.diagnostic(name, range) }
		InvalidImport {
			message := 'use `${target}.${name}` to access this declaration'
			return SemanticDiagnostic{range, .invalid_import, message}
		}
		MissingExport {
			message := 'module `${target.alias}` has no visible name `${name}`'
			return SemanticDiagnostic{range, .unknown_export, message}
		}
		MissingMember {
			message := 'type `${target.owner}` has no member `${name}`'
			return SemanticDiagnostic{range, .unknown_member, message}
		}
		hir.SymbolId { return none }
	}
}

fn (b &BodyBinder) issue(id ReferenceId) ?SemanticDiagnostic {
	target := b.target(id)
	ref := b.body.reference(id)
	if target != none && target !is hir.SymbolId {
		site := b.body.reference_sites.selection(id)?
		return target.diagnostic(ref.name, site)
	}
	if ref.kind != .callee { return none }
	callee := b.output(id)?.value?
	range := b.body.reference_sites.selection(id)?
	if callee is ValueType {
		typ := b.world.representation(callee, .value)?
		if typ.value_class() == .opaque { return none }
		message := '`${ref.name}` is not callable'
		return SemanticDiagnostic{range, .not_callable, message}
	}
	inputs := b.body.actuals.get(id)?
	args := b.body.arguments(inputs.range)
	count := args.len
	expected := callee.arity_violation(b.world, count)?
	if args.any(it is hir.InputKind && it == .spread) { return none }
	bound := if count < expected { 'at least' } else { 'at most' }
	message := 'expected ${bound} ${expected} arguments, got ${count}'
	return SemanticDiagnostic{range, .argument_count, message}
}

fn (call MemberReceiver) arity_violation(world &World, count int) ?int {
	if call is TypedCall {
		input := call.input
		if input == .unknown { return none }
		optional := input == .comparison && count == 0
		expected := int(input != .empty && !optional)
		return if count == expected { none } else { expected }
	}
	if call !is Callable { return none }
	params := call.parameters(world)?
	item := params.context.item()
	formals := item.formals
	declared := formals.len + int(call.unbound)
	if count == declared || item.modifiers.has(.incomplete) { return none }
	if count > declared {
		variadic := formals.len > 0 && formals.last().passing == .variadic
		return if variadic { none } else { declared }
	}
	for end := declared; end > count; end-- {
		formal := params.at(end - 1)?
		presence := params.presence(formal) or { continue }
		if presence == .required { return end }
	}
	return none
}

enum ParameterPresence {
	required
	optional
}

fn (e TypeEnvironment) presence(formal hir.Formal) ?ParameterPresence {
	if formal.passing == .variadic { return .optional }
	value := e.instantiate(formal.typ?)?
	typ := e.world.representation(value, .value)?
	match typ.shape.head() {
		.optional { return .optional }
		.nominal {}
		else { return .required }
	}
	head := typ.nominal() or { return .required }
	file := e.world.scope(head.owner.file)?
	item := file.index.item(head.owner)?
	return if item.modifiers.has(.options) { .optional } else { .required }
}

enum AssignmentMode {
	value
	argument
	element
}

fn (p TypePair) assign(world &World, mode AssignmentMode) Compatibility {
	mut want := p.left
	mut got := p.right
	mut use := mode
	for {
		want = world.representation(want, .value) or { return .unknown }
		got = world.representation(got, .value) or { return .unknown }
		layer := want.shape.head()
		other := got.shape.head()
		if layer == .nominal && other == .nominal { break }
		fallible := layer == .fallible && other == .nominal
		if fallible && got.head is Nominal { return .unknown }
		wrapped := layer in [.optional, .fallible]
		if use == .element && layer != other { break }
		if wrapped && layer != other {
			want = want.project(.unwrap) or { return .unknown }
			continue
		}
		if layer == .array && other == .fixed_array {
			got = got.project(.slice) or { return .unknown }
			continue
		}
		if layer != other || layer == .reference { break }
		mut left, mut right := want.shape, got.shape
		fit := left.align(mut right)
		if fit != .compatible { return fit }
		want = ValueType{ ...want, shape: left }
		got = ValueType{ ...got, shape: right }
		if !wrapped { use = .element }
	}
	return TypePair{want, got}.classify(world, use)
}

fn (p TypePair) classify(world &World, mode AssignmentMode) Compatibility {
	want, got := p.left, p.right
	plain := want.shape.head() == .nominal && got.shape.head() == .nominal
	if plain && want.head == got.head { return p.arguments() }
	left, right := want.value_class(), got.value_class()
	if left == .opaque || right == .opaque { return .unknown }
	if mode == .argument && left == .aggregate {
		return p.embedding(world)
	}
	numeric := match left {
		.integer { right == .integer }
		.floating { right in [.integer, .floating] }
		else { false }
	}
	allowed := numeric && mode != .element
	return if allowed { .compatible } else { .mismatch }
}
