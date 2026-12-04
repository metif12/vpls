module main

import encoding.utf8
import modules.analysis { Project, Source }
import modules.project { Module }
import modules.testkit.semantic { ProjectModel }
import modules.vfs { FileId, Store }
import rand

struct BodyNameSample {
	module_complete bool = true
mut:
	content string
	queries map[int]string
}

fn (mut s BodyNameSample) fragment(form string, target string) {
	s.content += '{\n'
	word := target.trim_string_left('blocked_')
	point := form.last_index(word) or { panic(form) }
	s.queries[s.content.len + point] = target
	s.content += form + '\n}\n'
}

fn (s &BodyNameSample) verify(library string) ! {
	mut store := &Store{}
	lib := store.set_disk('file:///body-lib.v', library)!
	app := store.open('untitled:body-names', 1, s.content)!
	mut lr := analysis.Files.new(store)
	mut ar := analysis.Files.new(store)
	view := store.view(app)!
	file := semantic.file(.file, view.text)!
	assert file.syntax.diagnostics.len == 0, s.content
	source := ar.source(view)!
	dependency := store.view(lib)!
	imported := lr.source(dependency)!
	inputs := [
		Module[analysis.Source]{'app', [source]},
		Module[analysis.Source]{'lib', [imported]},
	]
	before := Project.new(view.revision, inputs, none)!
	s.check(before, app, imported, true)
	ProjectModel{before}.verify(source)
	store.set_disk(dependency.uri, library.replace('pub ', ''))!
	changed := store.view(lib)!
	hidden := lr.source(changed)!
	current := store.view(app)!
	reused := ar.source(current)!
	updated := [
		Module[analysis.Source]{'app', [reused]},
		Module[analysis.Source]{'lib', [hidden]},
	]
	after := Project.new(reused.view.revision, updated, none)!
	s.check(after, app, hidden, false)
	s.check(before, app, imported, true)
}

fn (s &BodyNameSample) check(snapshot &Project, app FileId,
	dependency Source, exported bool) {
	library := dependency.view.text.content
	external_names := [
		'make',
		'@make',
		'value',
		'Item',
		'red',
		'field',
		'hidden',
		'inspect',
		'create',
		'fetch_row',
	]!
	for offset, name in s.queries {
		external := name in external_names
		visible := if external {
			exported && s.module_complete
		} else {
			name in ['T', 'U', 'seed']
		}
		link := snapshot.definition(app, offset) or {
			message := '${name}@${offset}: ${s.content}\n${library}'
			assert !visible, message
			continue
		}
		assert visible, '${name}: ${s.content}'
		assert link.source.start == offset
		owner := if external { dependency.view.id } else { app }
		assert link.target.symbol.owner.file == owner
		target := s.target(name, offset, library)
		assert link.target.selection.start == target, name
	}
}

fn (s &BodyNameSample) target(name string, offset int, library string) int {
	return match name {
		'T' { s.content.index('[T]') or { panic('T') } + 1 }
		'U' { s.content[..offset].last_index('[U]') or { panic('U') } + 1 }
		'seed' { s.content.index('seed int') or { panic('seed') } }
		else { library.index(name.trim_string_left('@')) or { panic(name) } }
	}
}

fn (mut s BodyNameSample) shaped_flow() !string {
	forms := {
		'&':           '*'
		'[]':          '[0]'
		'[3]':         '[0]'
		'map[string]': "['k']"
	}
	choices := forms.keys()
	mut typ := 'Item'
	mut operations := []string{}
	for _ in 0 .. rand.intn(8)! + 1 {
		layer := choices[rand.intn(choices.len)!]
		typ = layer + typ
		operations << forms[layer]
	}
	wrapper := ['?', '!', ''][rand.intn(3)!]
	typ = wrapper + typ
	mut expression := 'api.shaped()' + wrapper
	for index := operations.len - 1; index >= 0; index-- {
		operation := operations[index]
		expression = if operation == '*' {
			'(*(${expression}))'
		} else {
			'(${expression})${operation}'
		}
	}
	s.fragment('copy := ${expression}\ncopy.field', 'field')
	s.fragment('(${expression})[0].field', 'blocked_field')
	return 'pub fn shaped() ${typ} {}\n'
}

fn (mut s BodyNameSample) alias_flow() !string {
	forms := {
		'':            ''
		'&':           '*'
		'[]':          '[0]'
		'[3]':         '[0]'
		'map[string]': "['k']"
		'?':           '?'
	}
	choices := forms.keys()
	mut declarations := 'pub type Shape0 = Item\n'
	mut operations := []string{}
	depth := rand.intn(10)! + 1
	for i in 1 .. depth + 1 {
		layer := choices[rand.intn(choices.len)!]
		declarations += 'pub type Shape${i} = ${layer}Shape${i - 1}\n'
		operations << forms[layer]
	}
	mut expression := 'api.aliased()'
	mut steps := ''
	for i := operations.len - 1; i >= 0; i-- {
		steps += 'step${i} := ${expression}\n'
		operation := operations[i]
		expression = if operation == '*' {
			'(*step${i})'
		} else {
			'step${i}${operation}'
		}
	}
	s.fragment(steps + 'copy := ${expression}\ncopy.field', 'field')
	s.fragment('api.Shape0{field: seed}', 'field')
	s.fragment('api.result_alias()!.field', 'field')
	s.fragment('api.Paint.red', 'red')
	s.fragment('api.reader_alias().item.field', 'field')
	s.fragment('api.reader_alias().fetch_row().field', 'field')
	s.fragment('api.Shape0{}.inspect().field', 'field')
	s.fragment('api.Shape0.create().field', 'field')
	s.fragment('api.Shape0{}.own().field', 'field')
	s.fragment('api.loop()[0].field', 'blocked_field')
	return declarations + 'pub fn aliased() Shape${depth} {}\n' +
		'pub fn result_alias() !Shape0 {}\n' +
		'pub type Paint = Color\npub type ReaderAlias = Reader\n' +
		'pub fn reader_alias() ReaderAlias {}\n' +
		'pub fn (a Shape0) own() Shape0 {}\n' +
		'pub type Loop = []Loop\npub fn loop() Loop {}\n'
}

fn (mut s BodyNameSample) embedding_flow() !string {
	depth := rand.intn(8)! + 1
	mut declarations := 'pub struct Embed0 { Item }\n'
	for i in 1 .. depth + 1 {
		previous := 'Embed${i - 1}'
		reference := if rand.intn(2)! == 0 { '&' } else { '' }
		declarations += 'pub struct Left${i} { ${reference}${previous} }\n'
		declarations += 'pub struct Right${i} { ${previous} }\n'
		parents := 'Left${i}\nRight${i}'
		declarations += 'pub struct Embed${i} { ${parents} }\n'
	}
	declarations += 'pub type Embedded = Embed${depth}\n'
	declarations += 'pub struct Conflict { pub: field int }\n'
	declarations += 'pub struct Ambiguous { Embedded\nConflict }\n'
	declarations += 'pub interface Extended { Reader }\n'
	declarations += 'pub fn extended() Extended {}\n'
	declarations += 'pub interface BadReader { &Reader }\n'
	declarations += 'pub fn bad_reader() BadReader {}\n'
	declarations += 'pub type EmbeddedReaderAlias = Reader\n'
	declarations += 'pub struct AliasReader { EmbeddedReaderAlias }\n'
	declarations += 'pub struct Invalid { Embedded\nAbsent }\n'
	declarations += 'pub struct Recursive { &Recursive\nEmbedded }\n'
	s.fragment('x := api.Embedded{}\nx.field', 'field')
	s.fragment('x := api.Embedded{}\nx.Item.field', 'field')
	s.fragment('x := api.Embedded{}\nx.inspect().field', 'field')
	s.fragment('api.Embedded{field: seed}', 'field')
	s.fragment('api.extended().fetch_row().field', 'field')
	s.fragment('api.bad_reader().item.field', 'blocked_field')
	s.fragment('api.AliasReader{}.fetch_row().field', 'blocked_field')
	s.fragment('x := api.Ambiguous{}\nx.field', 'blocked_field')
	s.fragment('x := api.Invalid{}\nx.field', 'blocked_field')
	s.fragment('x := api.Recursive{}\nx.field', 'blocked_field')
	s.fragment('x := []api.Embedded{}\nx.field', 'blocked_field')
	return declarations
}

fn Campaign.body_names() ! {
	forms := {
		'api.make()':                                   'make'
		'consume(value)':                               'blocked_value'
		'consume(api.value)':                           'value'
		'consume(make)':                                'make'
		'api. /* 中😀 */ @make()':                      '@make'
		'x := api.Item{}':                              'Item'
		'x := []api.Item{}':                            'Item'
		'seed is api.Item':                             'Item'
		'seed as T':                                    'T'
		'cb := fn (p map[T][]api.Item) T { return p }': 'Item'
		'cb := fn (p T) T { return p }':                'T'
		'cb := fn [] [U](p U) U { return p }':          'U'
		'cb := fn () { api.make() }':                   'make'
		'cb := fn [seed] () { consume(seed) }':         'seed'
		'api := seed\napi.make()':                      'blocked_make'
		'api := seed\ncb := fn () { api.make() }':      'blocked_make'
		'value := seed\nvalue := seed\nconsume(value)': 'blocked_value'
		'cb := fn [absent] () { consume(absent) }':     'absent'
		'seed as api.make':                             'blocked_make'
		'C.make()':                                     'blocked_make'
		'api.Color.red':                                'red'
		'x := api.Item{field: seed}':                   'field'
		'x := api.Item{hidden: seed}':                  'blocked_hidden'
		'__offsetof(api.Item, hidden)':                 'hidden'
		'record.field':                                 'field'
		'x := api.Item{}\nx.field':                     'field'
		'x := api.Item{}\ncb := fn [x] () { x.field }': 'field'
		'cb := fn (p &api.Item) { p.field }':           'field'
		'cb := fn [record] () { record.field }':        'field'
		'cb := fn () { record.field }':                 'blocked_field'
		'record := 1\nrecord.field':                    'blocked_field'
		'x := []api.Item{}\nx.field':                   'blocked_field'
		'copy := record\ncopy.field':                   'field'
		'copy := &(api.Item{})\ncopy.field':            'field'
		'copy := ((record))\ncopy.field':               'field'
		'api.make().field':                             'field'
		'api.box().item.field':                         'field'
		'(api.box()).item.field':                       'field'
		'api.make.field':                               'blocked_field'
		'api.make()().field':                           'blocked_field'
		'record[0].field':                              'blocked_field'
		'api.maybe().field':                            'blocked_field'
		'record.hidden':                                'blocked_hidden'
		'api := seed\napi.Color.red':                   'blocked_red'
		'api := seed\nx := api.Item{field: seed}':      'blocked_field'
	}
	forms_with_shapes := {
		'api.rows()[0].field':                   'field'
		'api.fixed()[0].field':                  'field'
		"api.mapped()['k'].field":               'field'
		'api.maybe()?.field':                    'field'
		'api.fetch()!.field':                    'field'
		'api.fetch() or { return }.field':       'field'
		'(*(&record)).field':                    'field'
		'(*record).field':                       'blocked_field'
		'api.maybe()!.field':                    'blocked_field'
		'api.fetch()?.field':                    'blocked_field'
		'api.rows()[0]?.field':                  'blocked_field'
		'api.rows()[0]!.field':                  'field'
		'copy := &api.rows()\ncopy[0].field':    'field'
		'copy := &api.rows()\ncopy[0][0].field': 'blocked_field'
		'copy := &record\ncopy[0]!.field':       'field'
		'copy := &record\ncopy[0]?.field':       'blocked_field'
	}
	method_forms := {
		'record.inspect()':                                'inspect'
		'api.Item.create()':                               'create'
		'reader.fetch_row()':                              'fetch_row'
		'reader.item.field':                               'field'
		'reader.fetch_row().field':                        'field'
		'record.inspect().field':                          'field'
		'api.Item.create().field':                         'field'
		'cb := record.inspect\ncb().field':                'field'
		'cb := api.make\ncopy := cb\ncopy().field':        'field'
		'cb := record.inspect\nfn [cb] () { cb().field }': 'field'
		'record.create().field':                           'blocked_field'
		'api.Item.inspect().field':                        'blocked_field'
		'api.Reader{}.item.field':                         'blocked_field'
	}
	choices := forms.keys()
	prefix := '/* 中😀 */ '.repeat(rand.intn(3)!)
	complete := rand.intn(4)! != 0
	generated := if complete {
		''
	} else {
		'\$for field in T.fields { const generated = 1 }\n'
	}
	header := prefix + 'import lib as api { make, value }\n' + generated
	function := 'fn f[T](seed int, record api.Item, reader api.Reader) {\n'
	mut sample := BodyNameSample{
		module_complete: complete
		content:         header + function
	}
	sample.fragment('api.Color.red', 'red')
	sample.fragment('x := api.Item{field: seed}', 'field')
	sample.fragment('__offsetof(api.Item, hidden)', 'hidden')
	sample.fragment('record.field', 'field')
	sample.fragment('copy := record\ncopy.field', 'field')
	sample.fragment('copy := &(api.Item{})\ncopy.field', 'field')
	sample.fragment('(api.box()).item.field', 'field')
	sample.fragment('api.make().field', 'field')
	sample.fragment('x := api.Item{}\nx.field', 'field')
	sample.fragment('cb := fn [record] () { record.field }', 'field')
	for _ in 0 .. rand.intn(12)! + 1 {
		form := choices[rand.intn(choices.len)!]
		sample.fragment(form, forms[form])
	}
	for form, target in forms_with_shapes {
		sample.fragment(form, target)
	}
	for form, target in method_forms {
		sample.fragment(form, target)
	}
	shape := sample.shaped_flow()!
	aliases := sample.alias_flow()!
	embeds := sample.embedding_flow()!
	sample.content += '}'
	library := prefix + 'pub struct Item { hidden int\npub:\nfield int }\n' +
		'pub struct Holder { pub: item Item }\n' +
		'pub fn make() Item { return Item{} }\n' +
		'pub fn box() Holder { return Holder{} }\n' +
		'pub fn maybe() ?Item { return none }\n' +
		'pub interface Reader { item Item\nfetch_row() Item }\n' +
		'pub fn (i Item) inspect() Item { return i }\n' +
		'pub fn Item.create() Item { return Item{} }\n' +
		'pub fn fetch() !Item {}\npub fn rows() []Item {}\n' +
		'pub fn fixed() [3]Item {}\n' +
		'pub fn mapped() map[string]Item {}\n' + shape +
		'pub const value = 42\npub enum Color { red }\n' + aliases + embeds
	sample.verify(library)!
	mutated := Campaign.mutate(sample.content)!
	if utf8.validate_str(mutated) {
		Campaign.project_text(mutated)!
	}
}
