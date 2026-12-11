module main

import modules.lsp { Location }
import modules.text { Position, Range }
import rand

const scope_document = 'file:///scope/main.v'
const scope_names = ['a', 'b', 'it']!
const comparisons = ['sort', 'sorted']
const predicates = ['map', 'filter', 'any', 'all', 'count']
const array_sources = [
	'[box]',
	'[box]!',
	'[Holder{}].map(it.item)',
	'[1]ScopeBox{init: box}',
	'[]ScopeBox{len: 1, init: box}',
]
const array_steps = [
	'[..]',
	'[0..1]',
	'.clone()',
	'.reverse()',
	'.filter(it.score > 0)',
	'.sorted(b.score < a.score)',
	'.map(it)',
	'.map(keep)',
	'.map(fn (value ScopeBox) ScopeBox { return value })',
	'.map([it]).map(it[0])',
	'.map([it].map(it).first())',
	'.map(Holder{item: it}).map(it.item)',
	'.map(if it.score > 0 { it } else { box })',
	'.repeat(2)',
]
const array_reads = ['[0]', '[0] or { box }', '.first()', '.last()']

enum ScopeBinding {
	implicit
	missing
	missing_member
	predicate
}

type Binding = CallShape | Range | ScopeBinding

struct ScopeCall {
	prefix string
	depth  int
	locals []string
}

struct ScopeUse {
	name string
	site Range
	bind Binding
}

struct ScopeProgram {
mut:
	lines []string = ['module main']
	uses  []ScopeUse
	outer map[string]Binding
}

fn MutationSequence.pipeline() !MutationSequence {
	count := 2 + rand.intn(5)!
	mut slots := []int{cap: count}
	for _ in 0 .. count { slots << rand.intn(array_steps.len)! }
	return MutationSequence{slots, rand.u32()}
}

fn ScopeProgram.generate(plan MutationSequence) !ScopeProgram {
	seed := plan.context
	rand.seed([seed, seed >> 16])
	mut program := ScopeProgram{}
	program.lines << 'struct ScopeBox { '
	field := program.word('score', ' int }', none)
	program.lines << 'struct Holder { item ScopeBox }'
	program.lines << 'fn keep(box ScopeBox) ScopeBox { return box }'
	program.calls()!
	program.pipeline(plan.slots, field)!
	program.lines << '}'
	return program
}

fn (mut p ScopeProgram) word(name string, end string, use ?Binding) Range {
	row := p.lines.len - 1
	column := p.lines[row].len
	p.lines[row] += name + end
	start := Position{row, column}
	site := Range{start, Position{row, column + name.len}}
	if target := use { p.uses << ScopeUse{name, site, target} }
	return site
}

fn (mut p ScopeProgram) calls() ! {
	compare := rand.intn(2)! == 0
	methods := if compare { comparisons } else { predicates }
	method := rand.element(methods)!
	signature := 'fn (box ScopeBox) ${method}(value bool) bool'
	p.lines << signature + ' { return value }'
	p.lines << 'fn scope_test() {'
	for name in scope_names {
		if rand.intn(2)! == 0 { continue }
		p.lines << ''
		p.outer[name] = p.word(name, ' := 1', none)
	}
	p.lines << 'mut values := [1, 2]'
	p.lines << 'box := ScopeBox{}'
	mut arrays := ['values', '(values)']
	if method != 'sort' { arrays << '[1, 2]' }
	array := rand.element(arrays)! + '.${method}('
	object := rand.element(['box', '(box)', 'ScopeBox{}'])!
	box := object + '.${method}('
	locals := if compare { ['a', 'b'] } else { ['it'] }
	builtin := ScopeCall{array, 1, locals}
	ordinary := ScopeCall{box, 1, []}
	mut calls := [builtin, ordinary]
	mut names := locals.clone()
	if !compare {
		levels := 1 + rand.intn(3)!
		calls << ScopeCall{array + box.repeat(levels), levels + 1, locals}
		names << rand.element(scope_names)!
	}
	rand.shuffle(mut calls)!
	if compare { rand.shuffle(mut names)! }
	for call in calls {
		p.lines << call.prefix
		p.read(names[0], call.locals, ' < ')
		p.read(names[1], call.locals, ')'.repeat(call.depth))
	}
	for name in scope_names {
		p.lines << '_ = '
		p.read(name, [], '')
	}
}

fn (mut p ScopeProgram) read(name string, locals []string, tail string) {
	if name in locals {
		p.word(name, tail, Binding(ScopeBinding.implicit))
		return
	}
	bind := p.outer[name] or { Binding(ScopeBinding.missing) }
	p.word(name, tail, bind)
}

fn (mut p ScopeProgram) pipeline(slots []int, field Range) ! {
	source := array_sources[slots[0] % array_sources.len]
	mut parts := ['rows := ', source]
	for slot in slots[1..slots.len - 1] { parts << array_steps[slot] }
	p.lines << parts.join('')
	read := slots.last() % (array_reads.len + 1)
	predicate := read == array_reads.len
	last := if predicate { '.any(it' } else { array_reads[read] }
	tail := if predicate { ' > 0)' } else { '' }
	p.lines << '_ = rows' + last + '.'
	if rand.intn(2)! == 0 {
		p.word('score', tail, Binding(field))
	} else {
		p.word('missing', tail, Binding(ScopeBinding.missing_member))
	}
	p.arguments()!
}

fn (mut p ScopeProgram) arguments() ! {
	method := rand.element(['first', 'last', 'map', 'filter'])!
	required := int(method in ['map', 'filter'])
	count := rand.intn(3)!
	probe := CallShape{ required: required, actual: count }
	p.lines << '_ = rows.'
	args := []string{len: count, init: 'true'}
	p.word(method, '(' + args.join(', ') + ')', Binding(probe))
	check := rand.element(['all', 'count', 'any', 'filter'])!
	p.lines << '_ = rows.' + check + '('
	p.word('it.score', ')', Binding(ScopeBinding.predicate))
}

fn (p ScopeProgram) check(mut session SemanticSession) ! {
	session.update(scope_document, p.lines.join('\n'))!
	report := session.client.pull(scope_document, none)!
	mut issues := ProbeIssues.from(report)!
	probe := NavigationCheck.definition
	for read in p.uses {
		bind := read.bind
		read.verify(mut issues)!
		if bind is CallShape { continue }
		if bind == Binding(ScopeBinding.predicate) { continue }
		site := Location{scope_document, read.site}
		mut targets := []Location{}
		if bind is Range { targets << Location{scope_document, bind} }
		probe.verify(mut session.client, site, targets)!
	}
	issues.finish()!
}

fn (r ScopeUse) verify(mut issues ProbeIssues) ! {
	bind := r.bind
	if bind is CallShape { return bind.check(mut issues, r.site, false) }
	if bind !is ScopeBinding || bind == .implicit { return }
	if bind == .predicate {
		message := 'expected `bool`, got `int`'
		return issues.expect(r.site, 'type_mismatch', message)
	}
	if bind == .missing {
		message := 'unknown name `${r.name}`'
		return issues.expect(r.site, 'unknown_name', message)
	}
	message := 'type `ScopeBox` has no member `${r.name}`'
	issues.expect(r.site, 'unknown_member', message)!
}
