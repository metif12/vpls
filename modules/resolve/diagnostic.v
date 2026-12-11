module resolve

import modules.ast { ImportPath }
import modules.hir {
	BodyLowering,
	DeclarationHeader,
	HeaderRefs,
	ItemId,
	ReferenceId,
	Span,
	TypeClass,
}
import modules.vfs { FileId }
import modules.project { ResolvedModule }
import modules.syntax { Element }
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
	damaged  []Span
	bindings BindingBuffer
	bodies   BodyLowering
	issues   []SemanticDiagnostic
}

pub fn (w &World) diagnostics(file FileId, root Element,
	mut damaged []Span) ![]SemanticDiagnostic {
	labels := w.type_labels(file) or {
		return error('diagnostic source missing')
	}
	damaged.sort(a.start > b.start)
	mut query := DiagnosticQuery{
		TypeLabels: labels
		damaged:    damaged
		bodies:     BodyLowering.checking(w.control)
	}
	labels.index.walk(root, w.control, mut query)!
	query.issues.sort(a.start < b.start)
	return query.issues
}

fn (mut d DiagnosticQuery) visit(header DeclarationHeader, owner ItemId) !Span {
	node := header.syntax
	for d.damaged.len > 0 {
		next := d.damaged.last()
		if next.start > node.end { break }
		if next.end >= node.start { return Span{} }
		d.damaged.delete_last()
	}
	item := d.index.item(owner) or { return Span{} }
	if item.modifiers.has(.conditional) { return Span{} }
	if issue := d.missing_module(node, item) {
		d.issues << issue
		return Span{}
	}
	context := TypeContext.from(d.index, owner)
	if context != none { d.header(header, context) }
	body := d.bodies.body(node, owner) or { return Span{} }
	binder := d.bindings.binder(d.FileScope, body, context)
	d.check_global_shadows(body)!
	d.check(binder)!
	return body.range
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
		if globals.resolve(local.name, false) !is Definition { continue }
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
	if d.world.modules[module_id].path !is ResolvedModule { return none }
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
	for check in d.bodies.checks {
		expected := binder.expected_type(check.expected) or { continue }
		actual := binder.instance(check.actual) or { continue }
		if !d.world.incompatible(expected, actual) { continue }
		want := d.format(expected) or { continue }
		got := d.format(actual) or { continue }
		message := 'expected `${want}`, got `${got}`'
		d.issues << SemanticDiagnostic{check.range, .type_mismatch, message}
	}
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
	expected := callee.nearest_arity(b.world, count)?
	if expected == count { return none }
	if args.any(it is hir.InputKind && it == .spread) { return none }
	bound := if count < expected { 'at least' } else { 'at most' }
	message := 'expected ${bound} ${expected} arguments, got ${count}'
	return SemanticDiagnostic{range, .argument_count, message}
}

fn (call MemberReceiver) nearest_arity(world &World, count int) ?int {
	if call is TypedCall {
		if call.input == .unknown { return none }
		if call.input == .comparison { return int_min(count, 1) }
		return int(call.input != .empty)
	}
	if call !is Callable { return none }
	params := call.parameters(world)?
	item := params.context.item()
	formals := item.formals
	declared := formals.len + int(call.unbound)
	if count == declared || item.modifiers.has(.incomplete) { return none }
	variadic := formals.len > 0 && formals.last().passing == .variadic
	if count > declared { return if variadic { count } else { declared } }
	for end := declared; end > count; end-- {
		if params.required(params.at(end - 1)?) { return end }
	}
	return count
}

fn (e TypeEnvironment) required(formal hir.Formal) bool {
	if formal.passing == .variadic { return false }
	hint := formal.typ or { return false }
	value := e.instantiate(hint) or { return false }
	typ := e.world.representation(value, .value) or { return false }
	layer := typ.shape.head()
	if layer != .nominal { return layer != .optional }
	head := typ.nominal() or { return true }
	file := e.world.scope(head.owner.file) or { return false }
	item := file.index.item(head.owner) or { return false }
	return !item.modifiers.has(.options)
}

fn (typ ValueType) value_class() TypeClass {
	if typ.shape.head() != .nominal { return .opaque }
	head := typ.head
	if head is Nominal {
		return match head.kind {
			.aggregate { TypeClass.aggregate }
			.enumeration { .enumeration }
			else { .opaque }
		}
	}
	if head !is string { return .opaque }
	kind := TypeClass.builtin(head) or { return .opaque }
	return if kind == .character { TypeClass.integer } else { kind }
}

fn (w &World) incompatible(expected ValueType, actual ValueType) bool {
	mut want := w.representation(expected, .value) or { return false }
	mut got := w.representation(actual, .value) or { return false }
	for {
		layer := want.shape.head()
		other := got.shape.head()
		if layer == .fallible && got.nominal() != none { return false }
		use := match layer {
			.optional, .fallible { hir.ValueUse.unwrap }
			.array { hir.ValueUse.index }
			else { break }
		}
		if use == .index && other != layer { break }
		want = want.project(use) or { return false }
		if other == layer { got = got.project(use) or { return false } }
	}
	left, right := want.value_class(), got.value_class()
	if left == .floating && right == .integer { return false }
	if want.shape.head() == .array { return right !in [.opaque, .aggregate] }
	if got.shape.head() == .array { return left !in [.opaque, .aggregate] }
	if left == .opaque || right == .opaque { return false }
	if left != right { return true }
	if left == .enumeration { return want.head != got.head }
	if left != .aggregate || want.head == got.head { return false }
	base := want.nominal() or { return false }
	return !w.embeds(got, base)
}
