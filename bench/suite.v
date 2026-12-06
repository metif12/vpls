module main

import strconv
import time

@[flag]
enum Suite {
	all
	bodies
	inference
	coverage
	tokens
	symbols
	signature
	parser
	refresh
	references
	validation
	memory
	interactive
}

type Workload = fn (Benchmark) !

type SizedWorkload = fn (Benchmark, int) !

type Measurement = Workload | SizedWorkload

struct Case {
	run    Measurement @[required]
	suites Suite
}

const workloads = [
	Case{Benchmark.run_coverage, .coverage},
	Case{Benchmark.run_protocol, .all | .inference | .coverage},
	Case{Benchmark.run_text, .all},
	Case{Benchmark.run_lexer, .all},
	Case{Benchmark.run_parser, .all | .parser},
	Case{Benchmark.reparse_tail, .all},
	Case{Benchmark.run_diagnostics, .all},
	Case{Benchmark.run_symbols, .all | .symbols},
	Case{Benchmark.run_ast, .all},
	Case{Benchmark.run_selections, .all},
	Case{Benchmark.run_folding, .all},
	Case{Benchmark.run_items, .all},
	Case{Benchmark.run_resolve, .all},
	Case{Benchmark.run_type_refs, .all},
	Case{Benchmark.run_type_bindings, .all},
	Case{Benchmark.run_projects, .all},
	Case{Benchmark.run_project_revisions, .all},
	Case{Benchmark.local_revisions, .all},
	Case{Benchmark.run_workspaces, .all},
	Case{Benchmark.run_discovery, .all},
	Case{Benchmark.run_bodies, .all | .bodies},
	Case{Benchmark.run_body_prefix, .all | .coverage},
	Case{Benchmark.body_name_size, .all},
	Case{Benchmark.region_size, .all},
	Case{Benchmark.concurrent_size, .all},
	Case{Benchmark.language_size, .all},
	Case{Benchmark.run_members, .all},
	Case{Benchmark.value_flow_size, .all},
	Case{Benchmark.type_shape_size, .all},
	Case{Benchmark.callable_size, .all},
	Case{Benchmark.run_aliases, .all},
	Case{Benchmark.run_embeddings, .all},
	Case{Benchmark.reference_size, .all},
	Case{Benchmark.hover_size, .all},
	Case{Benchmark.run_semantic_tokens, .all | .tokens},
	Case{Benchmark.run_signature_help, .all | .signature},
	Case{Benchmark.run_type_definitions, .all | .inference},
	Case{Benchmark.workspace_symbol_size, .all | .symbols},
	Case{Benchmark.run_rename, .all},
	Case{Benchmark.run_completion, .all},
	Case{Benchmark.run_type_contexts, .all},
	Case{Benchmark.run_signatures, .all},
	Case{Benchmark.run_interactive, .all | .interactive},
	Case{Benchmark.run_reference_candidates, .all | .references | .interactive},
	Case{Benchmark.run_workspace_refresh, .all | .refresh | .interactive},
	Case{Benchmark.run_dependency_validation, .validation},
	Case{Benchmark.run_memory, .memory},
]

fn (suite Suite) run(args []string) ! {
	if args.len > 1 {
		return error('usage: bench [suite] [iterations]')
	}
	iterations := strconv.atoi(args[0] or { '20000' })!
	if iterations <= 0 {
		return error('iterations must be positive')
	}
	benchmark := Benchmark{iterations}
	for entry in workloads {
		if !entry.suites.has(suite) { continue }
		measure := entry.run
		if measure is Workload {
			measure(benchmark)!
			continue
		}
		series := measure as SizedWorkload
		for size in [10, 1000] { series(benchmark, size)! }
	}
}

const samples_per_run = 8

struct Sampling {
	batch Benchmark @[required]
mut:
	elapsed   []i64 = []i64{len: samples_per_run}
	watch     time.StopWatch
	sample    int = -1
	remaining int
}

@[inline]
fn (mut s Sampling) next() bool {
	if s.remaining > 0 {
		s.remaining--
		return true
	}
	if s.sample == s.elapsed.len {
		return false
	}
	if s.sample >= 0 {
		s.elapsed[s.sample] = s.watch.elapsed().nanoseconds()
	}
	s.sample++
	if s.sample == s.elapsed.len {
		return false
	}
	s.remaining = s.batch.iterations - 1
	s.watch.restart()
	return true
}

fn (s Sampling) report(name string) {
	s.batch.report(name, s.elapsed[1..])
}

struct Benchmark {
	iterations int
}

fn (b Benchmark) scaled(divisor int) Benchmark {
	return Benchmark{int_max(1, b.iterations / divisor)}
}

fn (b Benchmark) report(name string, samples []i64) {
	sorted := samples.sorted()
	median := f64(sorted[sorted.len / 2]) / b.iterations
	slowest := f64(sorted.last()) / b.iterations
	println('${name}: median=${median:.0f} ns/op; slowest=${slowest:.0f} ns/op')
}
