module main

import arrays
import json2
import modules.lsp { Diagnostic, DiagnosticReport, Location }
import modules.rpc { Payload }
import modules.testkit.protocol { Client, DocumentMethod }
import modules.text { Position, Range }
import rand

fn (e PositionEncoding) units_in(word string) int {
	if e.units == .utf8 { return word.len }
	mut count := 0
	for byte in word {
		if byte & 0xc0 == 0x80 { continue }
		count += 1 + int(e.units == .utf16 && byte >= 0xf0)
	}
	return count
}

fn (e PositionEncoding) locate(uri string, source string,
	name string) !Location {
	offset := source.index(name) or { return error('missing ${name}') }
	prefix := source.substr_unsafe(0, offset)
	line := prefix.count('\n')
	start := prefix.last_index_u8(`\n`) + 1
	column := e.units_in(prefix.substr_unsafe(start, offset))
	begin := Position{line, column}
	end := Position{line, column + e.units_in(name)}
	return Location{uri, Range{begin, end}}
}

struct Predicate {
	text   string
	active bool
}

fn Predicate.generate(arch string) !Predicate {
	atoms := [
		Predicate{'amd64', arch == 'amd64'},
		Predicate{'arm64', arch == 'arm64'},
		Predicate{'linux', true},
		Predicate{'windows', false},
	]
	mut condition := rand.element(atoms)!
	for _ in 0 .. rand.intn(5)! {
		condition = condition.combine(rand.element(atoms)!)!
	}
	return condition
}

fn (p Predicate) combine(right Predicate) !Predicate {
	left := '(${p.text})'
	operator := rand.element(['!', '&&', '||'])!
	if operator == '!' { return Predicate{'!${left}', !p.active} }
	active := if operator == '&&' {
		p.active && right.active
	} else {
		p.active || right.active
	}
	return Predicate{'${left} ${operator} ${right.text}', active}
}

type ModuleFiles = map[string]string

fn (mut files ModuleFiles) branch(start string, length int) string {
	mut path := start
	for _ in 0 .. length {
		name := 'dep${files.len}'
		files[path] += 'import ${name} as _\n'
		path = '/app/${name}/module.v'
		files[path] = 'module ${name}\n'
	}
	return path
}

struct GlobalProvider {
	name string
	site Location
}

struct ImportProgram {
	header    string
	gate      string
	caller    Location
	providers []GlobalProvider
}

fn (mut files ModuleFiles) imports(enc PositionEncoding) !ImportProgram {
	root := '/app/main.v'
	files['/app/v.mod'] = 'Module {}'
	files[root] = 'module main\n'
	shared := rand.intn(3)!
	depth := 1 + rand.intn(3)!
	base := files.branch(root, shared)
	reader := files.branch(base, depth)
	direct := rand.intn(2)! == 0
	branch := if direct { reader } else { base }
	hops := if direct { 0 } else { rand.intn(4)! }
	gate := files.branch(branch, hops)
	method := 'read_${rand.u32()}'
	padding := '/*中😀*/ '.repeat(1 + rand.intn(3)!)
	receiver := rand.element(['clock', '(clock)'])!
	body := '${padding}return ${receiver}.${method}()'
	files[reader] += 'pub fn run() int { ${body} }'
	caller := enc.locate('file://' + reader, files[reader], method)!
	mut providers := []GlobalProvider{}
	for i in 0 .. 2 + rand.intn(3)! {
		name := 'provider${i}'
		path := '/app/${name}/item.v'
		header := 'module ${name}\n__global clock Clock\nstruct Clock {}\n'
		signature := 'pub fn (c Clock) ${padding}${method}() int'
		files[path] = header + signature + ' { return ${i} }'
		site := enc.locate('file://' + path, files[path], method)!
		providers << GlobalProvider{name, site}
	}
	header := files[gate].all_before('\n') + '\n'
	imports := gate.all_before_last('/') + '/imports.v'
	files[imports] = header
	uri := 'file://' + imports
	return ImportProgram{header, uri, caller, providers}
}

struct ImportRoute {
	left  ?int
	right int = 1
	guard Predicate
}

fn (r ImportRoute) mutate(world &SemanticWorld) !ImportRoute {
	choice := rand.intn(4)!
	if r.left != none && choice == 0 {
		return ImportRoute{ ...r, guard: Predicate.generate(world.arch)! }
	}
	if r.left != none && choice == 1 {
		guard := Predicate{'!(${r.guard.text})', !r.guard.active}
		return ImportRoute{ ...r, guard: guard }
	}
	count := world.imports.providers.len
	previous := r.left or { count }
	next := 1 + rand.intn(count)!
	index := (previous + next) % (count + 1)
	left := if index == count { none } else { index }
	distance := 1 + rand.intn(count - 1)!
	right := (index + distance) % count
	return ImportRoute{left, right, r.guard}
}

fn (p ImportProgram) source(route ImportRoute) string {
	header := p.header
	slot := route.left or { return header }
	left := p.providers[slot].name
	right := p.providers[route.right].name
	guard := '$if ${route.guard.text} { import ${left} as _ }'
	return header + guard + ' $else { import ${right} as _ }'
}

fn (p ImportProgram) verify(mut client Client, route ImportRoute) ! {
	mut definitions := []Location{}
	mut references := []Location{}
	if left := route.left {
		slot := if route.guard.active { left } else { route.right }
		target := p.providers[slot].site
		definitions << target
		references = [target, p.caller]
	}
	definition := NavigationCheck.definition
	lookup := NavigationCheck.references
	definition.verify(mut client, p.caller, definitions)!
	lookup.verify(mut client, p.caller, references)!
}

struct EnumType {
	name    string
	members []string
}

fn EnumType.generate(slot int) !EnumType {
	stem := 'color_${rand.u32()}_${slot}'
	mut members := ['off', stem]
	for i in 0 .. 1 + rand.intn(5)! { members << '${stem}_${i}' }
	members.sort()
	return EnumType{'Kind${slot}', members}
}

struct EnumResult {
	domain EnumType
	prefix string
	before string
	after  string
}

fn (domain EnumType) query(local string) !EnumResult {
	word := rand.element(domain.members)!
	prefix := match rand.intn(4)! {
		0 { '' }
		1 { 'missing' }
		2 { word[..rand.intn(word.len)!] }
		else { word }
	}
	mut receiver := local
	if rand.intn(2)! == 0 { receiver = '(${local})' }
	compare := rand.element(['== .', '!= .', 'in [.', '!in [.'])!
	before := '/*中😀*/ if ${receiver} ${compare}'
	after := if compare.ends_with('[.') { '] {}' } else { ' {}' }
	return EnumResult{domain, prefix, before, after}
}

struct MutationSequence {
	slots   []int @[required]
	context u32
}

fn MutationSequence.tuple(count int) !MutationSequence {
	width := count + rand.intn(5)!
	mut slots := []int{len: count, init: index}
	for slots.len < width { slots << rand.intn(count)! }
	rand.shuffle(mut slots)!
	return MutationSequence{slots, rand.u32()}
}

fn (t MutationSequence) validate(size int) ! {
	if t.slots.len < 2 || t.slots.any(it < 0 || it >= size) {
		return error('invalid mutation sequence')
	}
}

fn (t MutationSequence) mutate(count int, suffix []int) !MutationSequence {
	at := rand.intn(t.slots.len)!
	if suffix.len > 0 {
		mut slots := t.slots[..at + 1].clone()
		for slot in suffix { slots << slot % count }
		return MutationSequence{slots, t.context}
	}
	if rand.intn(5)! == 0 { return MutationSequence{t.slots, rand.u32()} }
	mut slots := t.slots.clone()
	match rand.intn(4)! {
		0 { slots.insert(at, rand.intn(count)!) }
		1 { slots.delete_many(at, int(slots.len > 2)) }
		2 { slots[at] = rand.intn(count)! }
		else { rand.shuffle(mut slots)! }
	}
	seed := if slots == t.slots { rand.u32() } else { t.context }
	return MutationSequence{slots, seed}
}

fn (t MutationSequence) tuple_source(domains []EnumType) []string {
	mut lines := []string{}
	for domain in domains {
		lines << 'enum ${domain.name} {'
		lines << domain.members
		lines << '}'
	}
	slots := t.slots.map(domains[it])
	types := slots.map(it.name).join(', ')
	values := slots.map('${it.name}.${it.members[0]}').join(', ')
	lines << 'fn tuple() (${types}) { return ${values} }'
	lines << 'fn test_values() {'
	return lines
}

fn (t MutationSequence) check_tuple(mut session SemanticSession) ! {
	rand.seed([t.context, t.context >> 16])
	world := session.trace.world
	mut lines := t.tuple_source(world.domains)
	mut locals := []string{len: t.slots.len, init: 'v${index}'}
	if rand.intn(2)! == 0 { locals[rand.intn(locals.len)!] = '_' }
	lines << locals.join(', ') + ' := tuple()'
	mut queries := []EnumResult{}
	for slot, local in locals {
		if local == '_' { continue }
		domain := world.domains[t.slots[slot]]
		queries << domain.query(local)!
	}
	rand.shuffle(mut queries)!
	first := lines.len
	for query in queries {
		lines << query.before + query.prefix + query.after
	}
	lines << '}'
	source := lines.join(rand.element(['\n', '\r\n'])!)
	session.update(tuple_document, source)!
	for index, query in queries {
		column := world.encoding.units_in(query.before)
		start := Position{first + index, column}
		query.verify(mut session.client, start)!
	}
}

fn (r EnumResult) verify(mut client Client, start Position) ! {
	caret := Position{start.line, start.character + r.prefix.len}
	method := DocumentMethod{ name: 'completion' }
	reply := method.at(mut client.session, tuple_document, caret)
	if reply.outcome !is Payload { return error(reply.encode()) }
	payload := reply.outcome as Payload
	list := payload.decode[lsp.CompletionList]()!
	mut labels := list.items.map(it.label)
	labels.sort()
	expected := r.domain.members.filter(it.starts_with(r.prefix))
	if labels != expected {
		return error('${r.before}: expected ${expected}, got ${labels}')
	}
	for item in list.items {
		edit := lsp.TextEdit{Range{start, caret}, item.label}
		if item.kind == ?int(20) && item.text_edit == edit { continue }
		return error('${r.before}: unexpected completion edit ${item}')
	}
}

const probe_source_path = '/app/probes.v'
const probe_schema_path = '/app/schema.v'
const probe_document = 'file://' + probe_source_path
const probe_schema = 'file://' + probe_schema_path
const tuple_document = 'untitled:tuple'

enum ProbeForm {
	selector
	grouped
	initializer
	call
	method
}

const field_forms = [ProbeForm.selector, .grouped, .initializer]
const call_forms = [ProbeForm.call, .method]
const probe_forms = arrays.concat(field_forms, ...call_forms)

enum ParameterTail {
	fixed
	optional
	variadic
}

struct Scalar {
	name    string
	literal string
}

const probe_scalars = [
	Scalar{'int', '7'},
	Scalar{'string', "'bad'"},
	Scalar{'bool', 'true'},
]!

fn (s Scalar) wrap() !Scalar {
	value := s.literal
	expr := match rand.intn(5)! {
		0 { return Scalar{'[]' + s.name, '[${value}]'} }
		1 { '[${value}][0]' }
		2 { 'if true { ${value} } else { ${value} }' }
		3 { "{'key': ${value}}['key']" }
		else { '(${value})' }
	}
	return Scalar{s.name, expr}
}

fn Scalar.generate() !Scalar {
	mut value := rand.element(probe_scalars)!
	for _ in 0 .. rand.intn(4)! { value = value.wrap()! }
	return value
}

struct CallShape {
	required int
	tail     ParameterTail
	typ      string
}

struct CallProbe {
	initial CallShape
	changed CallShape
	args    []Scalar
}

fn CallProbe.generate() !CallProbe {
	tail := rand.element([ParameterTail.fixed, .optional, .variadic])!
	required := rand.intn(5)!
	maximum := required + int(tail == .optional)
	actual := match rand.intn(4)! {
		0 { int_max(0, required - 1) }
		1 { maximum + 1 }
		2 { required }
		else { maximum + rand.intn(5)! }
	}
	typ := Scalar.generate()!
	other := Scalar.generate()!.name
	next := if typ.name == other { '[]' + other } else { other }
	before := CallShape{required, tail, typ.name}
	after := CallShape{required + 1, tail, next}
	mut args := []Scalar{len: actual, init: typ}
	for slot in 0 .. actual {
		if rand.intn(3)! == 0 { args[slot] = Scalar.generate()! }
	}
	return CallProbe{before, after, args}
}

fn (c CallShape) parameters() string {
	typ := c.typ
	mut params := []string{len: c.required, init: 'p${index} ${typ}'}
	if c.tail == .optional { params << 'last ?${typ}' }
	if c.tail == .variadic { params << 'rest ...${typ}' }
	return params.join(', ')
}

fn (c CallShape) check(mut out ProbeIssues, site Range, args []Scalar) ! {
	minimum := c.required
	maximum := minimum + int(c.tail == .optional)
	actual := args.len
	if actual < minimum {
		message := 'expected at least ${minimum} arguments, got ${actual}'
		out.expect(site, 'argument_count', message)!
	}
	if c.tail != .variadic && actual > maximum {
		message := 'expected at most ${maximum} arguments, got ${actual}'
		out.expect(site, 'argument_count', message)!
	}
	mut column := site.end.character + 1
	for slot, arg in args {
		if slot >= maximum && c.tail != .variadic { break }
		start := Position{site.start.line, column}
		end := Position{start.line, column + arg.literal.len}
		column = end.character + 2
		if arg.name == c.typ { continue }
		optional := slot == minimum && c.tail == .optional
		typ := if optional { '?' + c.typ } else { c.typ }
		message := 'expected `${typ}`, got `${arg.name}`'
		out.expect(Range{start, end}, 'type_mismatch', message)!
	}
}

struct DiagnosticProbe {
	form  ProbeForm
	name  string
	range Range
	call  ?CallProbe
}

const probe_padding = '/*中😀*/ '

fn (form ProbeForm) emit(mut lines []string, column int) !DiagnosticProbe {
	prefix := match form {
		.selector { '_ = record.' }
		.grouped { '_ = (record).' }
		.initializer { '_ = Record{' }
		.call { '' }
		.method { 'record.' }
	}
	row := lines.len
	name := 'probe_${row}_${rand.u32()}'
	start := Position{row, column + prefix.len}
	end := Position{row, start.character + name.len}
	range := Range{start, end}
	base := probe_padding + prefix + name
	if form !in [.call, .method] {
		lines << if form == .initializer { base + ': 0}' } else { base }
		return DiagnosticProbe{form, name, range, none}
	}
	call := CallProbe.generate()!
	args := call.args.map(it.literal)
	lines << base + '(${args.join(', ')})'
	return DiagnosticProbe{form, name, range, call}
}

type DiagnosticProbes = []DiagnosticProbe

fn (mut files ModuleFiles) probes(enc PositionEncoding) !DiagnosticProbes {
	mut lines := ['module main', 'fn inspect() {', 'record := Record{}']
	mut probes := DiagnosticProbes{}
	field := rand.element(field_forms)!
	call := rand.element(call_forms)!
	mut forms := [field, call]
	for _ in 0 .. rand.intn(3)! {
		forms << rand.element(probe_forms)!
	}
	rand.shuffle(mut forms)!
	column := enc.units_in(probe_padding)
	for form in forms { probes << form.emit(mut lines, column)! }
	lines << '}'
	files[probe_source_path] = lines.join(rand.element(['\n', '\r\n'])!)
	files[probe_schema_path] = probes.schema(0)
	return probes
}

fn (p DiagnosticProbes) schema(mask u32) string {
	mut fields := ['module main', 'struct Record {']
	mut functions := []string{}
	for i, probe in p {
		enabled := mask & (u32(1) << i) != 0
		if probe.call == none && enabled { fields << '${probe.name} int' }
		call := probe.call or { continue }
		signature := if enabled { call.changed } else { call.initial }
		params := signature.parameters()
		receiver := if probe.form == .method { '(r Record) ' } else { '' }
		functions << 'fn ${receiver}${probe.name}(${params}) {}'
	}
	fields << '}'
	fields << functions
	return fields.join('\n')
}

struct ProbeIssues {
	items []Diagnostic
mut:
	next int
}

fn (mut p ProbeIssues) expect(range Range, code string, message string) ! {
	issue := p.items[p.next] or { return error('missing ${message}') }
	p.next++
	want := Diagnostic{range, 1, 'semantic.' + code, 'vpls', message}
	if issue == want { return }
	return error('expected ${message}, got ${json2.encode(issue)}')
}

fn (p DiagnosticProbe) check(mut issues ProbeIssues, enabled bool) ! {
	if call := p.call {
		signature := if enabled { call.changed } else { call.initial }
		return signature.check(mut issues, p.range, call.args)
	}
	if enabled { return }
	message := 'type `Record` has no member `${p.name}`'
	issues.expect(p.range, 'unknown_member', message)!
}

fn ProbeIssues.from(report DiagnosticReport) !ProbeIssues {
	if report.kind != .full || report.result_id == '' {
		return error('expected a fresh diagnostic report')
	}
	items := report.items or { return error('missing diagnostic items') }
	return ProbeIssues{ items: items }
}

fn (issues ProbeIssues) finish() ! {
	extra := issues.items[issues.next] or { return }
	return error('unexpected ${json2.encode(extra)}')
}

fn (p DiagnosticProbes) verify(report DiagnosticReport, mask u32) ! {
	mut issues := ProbeIssues.from(report)!
	for slot, probe in p {
		probe.check(mut issues, mask & (u32(1) << slot) != 0)!
	}
	issues.finish()!
}
