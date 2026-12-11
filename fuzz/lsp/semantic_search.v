module main

import json2
import modules.project { BuildConfig, Directory, Discovery }
import modules.testkit.io { Memory }
import modules.testkit.protocol { Client }
import math { min }
import os
import os.filelock
import modules.vfs
import rand

enum SemanticTarget as u8 {
	imports
	diagnostics
	tuple
	scope
}

const semantic_targets = [
	SemanticTarget.imports,
	.diagnostics,
	.tuple,
	.scope,
]!

struct SemanticState {
mut:
	route ImportRoute
	mask  u32
	tuple MutationSequence
	scope MutationSequence
}

struct SemanticSeed {
	origin u32 @[required]
mut:
	world ?&SemanticWorld @[skip]
	state SemanticState   @[required]
}

@[heap]
struct SemanticWorld {
	encoding    PositionEncoding
	arch        string
	source      Discovery
	size        int
	imports     ImportProgram
	diagnostics DiagnosticProbes
	domains     []EnumType
}

fn SemanticWorld.generate(origin u32) !&SemanticWorld {
	rand.seed([origin, origin >> 16])
	encoding := rand.element(position_encodings)!
	arch := rand.element(['amd64', 'arm64'])!
	mut files := ModuleFiles{}
	program := files.imports(encoding)!
	probes := files.probes(encoding)!
	count := 2 + rand.intn(5)!
	mut domains := []EnumType{cap: count}
	for slot in 0 .. count { domains << EnumType.generate(slot)! }
	files['/vlib/builtin/builtin.v'] = 'module builtin'
	files['/scope/v.mod'] = 'Module {}'
	files['/scope/main.v'] = 'module main'
	disk := Memory.from_files(files)
	config := BuildConfig.from_platform('linux', arch)!
	builtin := Directory{'builtin', '/vlib/builtin'}
	source := Discovery{ fs: disk, config: config, implicit: [builtin] }
	return &SemanticWorld{
		encoding:    encoding
		arch:        arch
		source:      source
		size:        files.len + domains.len
		imports:     program
		diagnostics: probes
		domains:     domains
	}
}

fn SemanticSeed.generate(origin u32) !SemanticSeed {
	world := SemanticWorld.generate(origin)!
	route := ImportRoute{ guard: Predicate.generate(world.arch)! }
	mask := u32(rand.intn(1 << world.diagnostics.len)!)
	tuple := MutationSequence.tuple(world.domains.len)!
	scope := MutationSequence.pipeline()!
	state := SemanticState{route, mask, tuple, scope}
	return SemanticSeed{origin, world, state}
}

fn (s SemanticSeed) validate(world &SemanticWorld) ! {
	route := s.state.route
	count := world.imports.providers.len
	if route.left < -1 || route.left >= count {
		return error('invalid route')
	}
	if route.right < 0 || route.right >= count {
		return error('invalid provider')
	}
	s.state.tuple.validate(world.domains.len)!
	s.state.scope.validate(array_steps.len)!
	if s.state.mask >> world.diagnostics.len != 0 {
		return error('invalid diagnostic schema')
	}
}

struct SemanticStep {
	target SemanticTarget
	seed   u32
	suffix []int
}

struct SemanticTrace {
	start SemanticSeed @[required]
mut:
	steps []SemanticStep
}

fn SemanticTrace.replay(path string) ! {
	trace := json2.decode[SemanticTrace](os.read_file(path)!)!
	trace.run()!
}

fn (t SemanticTrace) run() ! {
	mut session := t.start.session()!
	for step in t.steps { session.apply(step)! }
}

fn (t SemanticTrace) reproduces(failure IError) bool {
	t.run() or { return err.msg() == failure.msg() }
	return false
}

struct SemanticSession {
	world  &SemanticWorld
	client &Client
mut:
	seed    SemanticSeed
	trace   SemanticTrace
	visited u32
	report  ?string
}

fn (seed SemanticSeed) session() !&SemanticSession {
	world := seed.world or { SemanticWorld.generate(seed.origin)! }
	seed.validate(world)!
	client := Client.start(world.encoding.wire, source: world.source)!
	return &SemanticSession{
		world:  world
		client: client
		seed:   SemanticSeed{ ...seed, world: world }
		trace:  SemanticTrace{ start: seed }
	}
}

fn (mut s SemanticSession) apply(step SemanticStep) ! {
	mut state := &s.seed.state
	world := s.world
	s.trace.steps << step
	bit := u32(1) << int(step.target)
	if s.visited & bit == 0 { s.check(step.target)! }
	s.visited |= bit
	rand.seed([step.seed, step.seed >> 16])
	width := world.diagnostics.len
	domains := world.domains.len
	steps := array_steps.len
	match step.target {
		.scope { state.scope = state.scope.mutate(steps, step.suffix)! }
		.imports { state.route = state.route.mutate(world)! }
		.diagnostics { state.mask ^= u32(1) << rand.intn(width)! }
		.tuple { state.tuple = state.tuple.mutate(domains, step.suffix)! }
	}
	s.check(step.target)!
}

fn (mut s SemanticSession) update(uri string, source string) ! {
	store := s.client.store
	id := store.id(uri) or { vfs.FileId(-1) }
	if !store.is_open(id) {
		s.client.open(uri, 1, source)!
		return
	}
	s.client.change(uri, s.trace.steps.len + 1, source)!
}

fn (mut s SemanticSession) check(target SemanticTarget) ! {
	state := s.seed.state
	world := s.world
	if target == .scope {
		program := ScopeProgram.generate(state.scope)!
		return program.check(mut s)
	}
	if target == .tuple { return state.tuple.check_tuple(mut s) }
	if target == .imports {
		program := world.imports
		s.update(program.gate, program.source(state.route))!
		return program.verify(mut s.client, state.route)
	}
	probes := world.diagnostics
	s.update(probe_schema, probes.schema(state.mask))!
	report := s.client.pull(probe_document, s.report)!
	s.report = report.result_id
	return probes.verify(report, state.mask)
}

struct SemanticSearch {
	SearchCorpus[SemanticSeed]
mut:
	active   ?&SemanticSession
	coverage ExecutionCoverage
	fresh    int
}

fn (s &SemanticSearch) mutation(visited u32) !SemanticStep {
	start := rand.intn(semantic_targets.len)!
	mut target := semantic_targets[start]
	for offset in 0 .. semantic_targets.len {
		slot := (start + offset) % semantic_targets.len
		if visited & (u32(1) << slot) != 0 { continue }
		target = semantic_targets[slot]
		break
	}
	step := SemanticStep{ target: target, seed: rand.u32() }
	if target !in [.tuple, .scope] || rand.u32() % 4 != 0 { return step }
	parent := s.sample() or { return step }
	state := parent.state
	plan := if target == .tuple { state.tuple } else { state.scope }
	cut := rand.intn(plan.slots.len)!
	return SemanticStep{ ...step, suffix: plan.slots[cut..] }
}

fn (mut s SemanticSearch) session() !&SemanticSession {
	if session := s.active { return session }
	seed := s.parent() or {
		s.fresh++
		SemanticSeed.generate(rand.u32())!
	}
	session := seed.session() or {
		trace := SemanticTrace{ start: seed }
		return Campaign.reproduction('semantic', trace, err)
	}
	s.active = session
	return session
}

fn (mut s SemanticSearch) exercise(seed u32) ! {
	rand.seed([seed, seed >> 16])
	mutation_seed := rand.u32()
	mut session := s.session()!
	rand.seed([mutation_seed, seed])
	step := s.mutation(session.visited)!
	reschedule := rand.u32() % 4 == 0
	ExecutionCoverage.begin()
	session.apply(step) or {
		return Campaign.reproduction('semantic', session.trace, err)
	}
	novel := s.record(session)
	swept := session.trace.steps.len >= semantic_targets.len
	if swept && !reschedule { s.active = none }
	if reschedule && !novel { s.active = none }
}

fn (mut s SemanticSearch) record(session &SemanticSession) bool {
	route, novel := s.coverage.observe()
	if !novel && route !in s.slots { return false }
	state := session.seed.state
	size := session.world.size + state.tuple.slots.len
	cost := size + state.scope.slots.len + state.route.guard.text.len
	sample := Witness[SemanticSeed]{session.seed, cost, 1}
	return s.retain(route, sample)
}

struct ProjectCorpus {
	path string
mut:
	contents string
	build    u64
	hits     map[u64]u64
}

struct SemanticArchive {
	build u64                           @[required]
	seen  []u64                         @[required]
	paths map[u64]Witness[SemanticSeed] @[required]
}

fn (a SemanticArchive) rebuild(mut search SemanticSearch) ! {
	for feature, sample in a.paths {
		if sample.hits == 0 { return error('invalid corpus transition') }
		search.active = sample.input.session()!
		search.exercise(u32(feature))!
	}
	search.active = none
}

fn (mut c ProjectCorpus) restore(mut search SemanticSearch) ! {
	content := os.read_file(c.path) or {
		if os.is_not_exist(err) { return }
		return err
	}
	if content != '' && content == c.contents { return }
	archive := json2.decode[SemanticArchive](content)!
	if archive.build != c.build {
		archive.rebuild(mut search)!
		c.contents = content
		return
	}
	search.coverage.merge(archive.seen)!
	for feature, sample in archive.paths {
		if sample.hits == 0 { return error('invalid corpus transition') }
		prior := c.hits[feature]
		hits := sample.hits - min(prior, sample.hits)
		delta := Witness[SemanticSeed]{ ...sample, hits: hits }
		search.retain(feature, delta)
		c.hits[feature] = sample.hits
	}
	c.contents = content
}

fn (mut c ProjectCorpus) save(mut search SemanticSearch) ! {
	path := c.path
	os.mkdir_all(os.dir(path))!
	sidecar := '${path}.lock'
	mut file := os.open_append(sidecar)!
	file.close()
	mut guard := filelock.new_file(sidecar)
	guard.acquire()!
	defer { guard.release() }
	c.restore(mut search)!
	mut paths := map[u64]Witness[SemanticSeed]{}
	for feature, index in search.slots {
		paths[feature] = search.seeds[index]
	}
	archive := SemanticArchive{c.build, search.coverage.seen, paths}
	content := json2.encode(archive)
	temp := '${path}.${os.getpid()}.tmp'
	os.write_file(temp, content)!
	os.rename(temp, path)!
	c.contents = content
	for feature, sample in archive.paths { c.hits[feature] = sample.hits }
}
