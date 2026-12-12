module main

import modules.lsp { Location }
import modules.testkit.protocol { Client }
import modules.text { Position, Range }
import rand

const scope_document = 'file:///scope/main.v'
const optional_box_error = 'expected `ScopeBox`, got `?ScopeBox`'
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
	optional
}

type Expect = CallProbe | Range | ScopeBinding

struct ScopeCall {
	prefix string
	depth  int
	locals []string
}

struct ScopeUse {
	name string
	site Range
	bind Expect
}

struct ScopeProgram {
mut:
	lines []string = ['module main']
	uses  []ScopeUse
	outer map[string]Expect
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
	program.guarded(field)!
	program.fields(field)!
	program.calls()!
	program.pipeline(plan.slots, field)!
	program.lines << '}'
	return program
}

fn (mut p ScopeProgram) optional(value string) {
	p.lines << '_ = keep('
	p.word(value, ')', Expect(ScopeBinding.optional))
}

fn (mut p ScopeProgram) fields(field Range) ! {
	depth := rand.intn(4)!
	p.lines << 'struct Packet0 { mut: value ?ScopeBox }'
	for level in 0 .. depth {
		p.lines << 'struct Packet${level + 1} { mut: inner Packet${level} }'
	}
	typ := 'Packet${depth}'
	p.lines << 'fn inspect(left ${typ}, right ${typ}) {'
	mut objects := ['left', 'right']
	rand.shuffle(mut objects)!
	member := '.inner'.repeat(depth) + '.value'
	path := objects[0] + member
	other := objects[1] + member
	grouped := '(' + objects[0] + ')' + member
	subject := rand.element([path, '(${path})', grouped])!
	test := rand.element([subject + ' != none', 'none != ' + subject])!
	p.lines << 'if ' + test + ' && ' + path + '.'
	p.word('score', ' > 0 {', Expect(field))
	p.lines << '_ = keep(' + path + ')'
	p.optional(other)
	p.lines << '}'
	p.optional(path)
	value := 'packet' + member
	parent := '.inner'.repeat(rand.intn(depth + 1)!)
	p.lines << 'mut packet := ' + objects[0]
	p.lines << 'if ${value} == none { return }'
	p.lines << '${value} = keep(${value})'
	p.lines << '_ = keep(${value})'
	p.lines << 'packet' + parent + ' = ' + objects[1] + parent
	p.optional(value)
	p.lines << '}'
}

fn (mut p ScopeProgram) guarded(field Range) ! {
	p.lines << '@[noreturn]'
	p.lines << 'fn halt() { for {} }'
	p.lines << 'fn resume() {}'
	p.lines << 'fn probe(input ?ScopeBox, other ?ScopeBox) {'
	p.lines << 'mut box := input'
	fallback := rand.element(['return', 'halt()', 'resume()', '_ = 0'])!
	exits := fallback in ['return', 'halt()']
	present := rand.intn(2)! == 0
	op := if present { ' != ' } else { ' == ' }
	subject := rand.element(['box', '(box)', '((box))'])!
	mut sides := [subject, 'none']
	rand.shuffle(mut sides)!
	writable := sides.first() == 'box' && rand.intn(2)! == 0
	prefix := if writable { 'if mut ' } else { 'if ' }
	test := prefix + sides.join(op)
	join := if present { ' && ' } else { ' || ' }
	if rand.intn(2)! == 0 {
		p.lines << test + join + 'box.'
		p.word('score', ' > 0 {', Expect(field))
	} else {
		p.lines << test + ' {'
	}
	if !present { p.lines << fallback + ' } else {' }
	if writable && rand.intn(2)! == 0 { p.lines << 'box = keep(box)' }
	p.lines << '_ = keep(box).'
	p.word('score', '', Expect(field))
	p.lines << '_ = box.'
	p.word('missing', '', Expect(ScopeBinding.missing_member))
	p.lines << if present { '} else { ' + fallback + ' }' } else { '}' }
	if exits {
		p.lines << 'box = keep(box)'
		p.lines << '_ = box.'
		p.word('score', '', Expect(field))
		p.lines << rand.element(['box = none', 'box = other'])!
	}
	p.optional('box')
	p.optional('other')
	for _ in 0 .. rand.intn(4)! {
		p.lines << rand.element(['box = other', 'box = input'])!
		guard := rand.element(['if ', 'if mut '])!
		p.lines << guard + 'box != none {'
		p.lines << '_ = box.'
		p.word('score', '', Expect(field))
		p.lines << '_ = keep(box)'
		p.lines << '}'
		p.optional('box')
	}
	p.lines << '}'
}

fn (mut p ScopeProgram) word(name string, end string, use ?Expect) Range {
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
		p.word(name, tail, Expect(ScopeBinding.implicit))
		return
	}
	bind := p.outer[name] or { Expect(ScopeBinding.missing) }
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
		p.word('score', tail, Expect(field))
	} else {
		p.word('missing', tail, Expect(ScopeBinding.missing_member))
	}
	p.arguments()!
}

fn (mut p ScopeProgram) arguments() ! {
	method := rand.element(['first', 'last', 'map', 'filter'])!
	required := int(method in ['map', 'filter'])
	count := rand.intn(3)!
	shape := CallShape{ required: required, typ: 'bool' }
	args := []Scalar{len: count, init: Scalar{'bool', 'true'}}
	probe := CallProbe{shape, shape, args}
	p.lines << '_ = rows.'
	values := args.map(it.literal).join(', ')
	p.word(method, '(${values})', Expect(probe))
	check := rand.element(['all', 'count', 'any', 'filter'])!
	p.lines << '_ = rows.' + check + '('
	p.word('it.score', ')', Expect(ScopeBinding.predicate))
}

fn (p ScopeProgram) check(mut session SemanticSession) ! {
	session.update(scope_document, p.lines.join('\n'))!
	report := session.client.pull(scope_document, none)!
	mut issues := ProbeIssues.from(report)!
	for read in p.uses { read.verify(mut session.client, mut issues)! }
	issues.finish()!
}

fn (r ScopeUse) verify(mut client Client, mut issues ProbeIssues) ! {
	bind := r.bind
	if bind is CallProbe {
		return bind.initial.check(mut issues, r.site, bind.args)
	}
	if bind is ScopeBinding {
		r.diagnose(bind, mut issues)!
		if bind in [.predicate, .optional] { return }
	}
	mut targets := []Location{}
	if bind is Range { targets << Location{scope_document, bind} }
	site := Location{scope_document, r.site}
	NavigationCheck.definition.verify(mut client, site, targets)!
}

fn (r ScopeUse) diagnose(kind ScopeBinding, mut issues ProbeIssues) ! {
	name := r.name
	code, message := match kind {
		.implicit { return }
		.predicate { 'type_mismatch', 'expected `bool`, got `int`' }
		.optional { 'type_mismatch', optional_box_error }
		.missing { 'unknown_name', 'unknown name `${name}`' }
		.missing_member {
			'unknown_member', 'type `ScopeBox` has no member `${name}`'
		}
	}
	issues.expect(r.site, code, message)!
}
