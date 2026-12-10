module server

import json2
import modules.lsp { Color, ColorInformation, ColorPresentation }
import modules.rpc { RemoteError }
import modules.project { Module }
import modules.vfs { FileId }
import modules.testkit.protocol { Client }
import modules.text { Edit, Encoding, Position, Range, Snapshot }

const color_uri = 'untitled:colors'
const color_document = lsp.DocumentIdentifier{color_uri}
const color_params = lsp.DocumentParams{color_document}
const list_colors = 'textDocument/documentColor'
const present_color = 'textDocument/colorPresentation'

struct ColorRequest {
	document lsp.DocumentIdentifier @[json: 'textDocument']
	range    Range
	color    Color
}

fn (r ColorRequest) presentations(mut client Client) ![]ColorPresentation {
	params := json2.encode(r)
	return client.result[[]ColorPresentation](present_color, params)
}

fn test_hex_colors_keep_quotes_and_use_the_negotiated_encoding() {
	source := 'fn main() { print("😀中"); print(r"#AbC8") }\r\n'
	snapshot := Snapshot.new(source)!
	start := source.index('#')?
	selected := Color{1, 0, 1, 0.2}
	encodings := {
		'utf-8':  Encoding.utf8
		'utf-16': .utf16
		'utf-32': .utf32
	}
	for name, encoding in encodings {
		mut client := Client.start(name)!
		client.open(color_uri, 1, source)!
		params := json2.encode(color_params)
		items := client.result[[]ColorInformation](list_colors, params)!
		range := snapshot.range(start, start + 5, encoding)!
		expected := Color{170 / 255.0, 187 / 255.0, 0.8, 136 / 255.0}
		assert items == [ColorInformation{range, expected}]
		request := ColorRequest{color_document, range, selected}
		choices := request.presentations(mut client)!
		assert choices.map(it.label) == ['#F0F3', '#FF00FF33']
		assert choices.map(it.text_edit.range) == [range, range]
		assert choices.map(it.text_edit.new_text) == choices.map(it.label)
	}
}

const palette_uri = 'file:///palette/colors.v'
const palette_source = [
	'module palette',
	'pub struct Color { pub: r u8 g u8 b u8 a u8 = 255 }',
	'pub fn rgb(r u8, g u8, b u8) Color { return Color{r,g,b,255} }',
	'pub fn rgba(r u8, g u8, b u8, a u8) Color { return Color{r,g,b,a} }',
	'pub fn hex(packed u32) Color { return Color{} }',
	'pub fn frgb[T](r T, g T, b T) Color { return frgba(r,g,b,1.0) }',
	'pub fn frgba[T](r T, g T, b T, a T) Color { return Color{} }',
].join('\n')

fn color_workspace(source string) !&Client {
	mut client := Client.start('utf-16')!
	client.open(color_uri, 1, source)!
	app := client.store.id(color_uri) or { return error('missing input') }
	lib := client.store.set_disk(palette_uri, palette_source)!
	other := client.store.set_disk('file:///other/hex.v',
		'module other\npub fn hex(word u32) string { return word.hex() }')!
	group := [
		Module[FileId]{'main', [app]},
		Module[FileId]{'palette', [lib]},
		Module[FileId]{'other', [other]},
	]
	client.modules(group)
	return client
}

fn test_color_constructor_edits_round_trip_with_trivia() {
	prefix := 'import palette as ink { Color, rgb }\nconst c = '
	with_comment := 'ink.rgba(0xff, /*g*/ 128, 0, 51,)'
	with_fields := 'Color{r: 255, g: 128, a: 51, b: 0 }'
	normalized := 'ink.frgba(1.0, 0.5019607843137255, 0.0, 0.2)'
	samples := {
		'ink.rgb(0xff, /*g*/ 0, 0,)':     with_comment
		'rgb(0, 0, 0)':                   'ink.rgba(255, 128, 0, 51)'
		'ink.frgb(0.0, 0.0, 0.0)':        normalized
		'ink.frgba(-1.0, 2.0, 0.0, 0.2)': normalized
		'ink.rgba(255, 0, 0, 51)':        'ink.rgba(255, 128, 0, 51)'
		'ink.hex(0xAA00_FF00)':           'ink.rgba(255, 128, 0, 51)'
		'Color{0, 128, 0, 255}':          'Color{255, 128, 0, 51}'
		'Color{ b: 4 }':                  with_fields
		'Color{}':                        'Color{r: 255, g: 128, a: 51}'
		"'#369'":                         "'#ff800033'"
		'"#12345678"':                    '"#ff800033"'
	}
	selected := Color{1, 0.5, 0, 0.2}
	expected := Color{1, 128 / 255.0, 0, 0.2}
	args := json2.encode(color_params)
	for before, after in samples {
		mut client := color_workspace(prefix + before)!
		items := client.result[[]ColorInformation](list_colors, args)!
		assert items.len == 1, before
		range := items[0].range
		request := ColorRequest{color_document, range, selected}
		choices := request.presentations(mut client)!
		edit := choices[0].text_edit
		assert edit.range == range
		changes := [Edit{range, edit.new_text}]
		client.store.change(color_uri, 2, changes, .utf16)!
		view := client.store.view(client.store.id(color_uri)?)!
		assert view.text.content == prefix + after
		updated := client.result[[]ColorInformation](list_colors, args)!
		assert updated.len == 1
		assert updated[0].color == expected
	}
}

fn test_presentations_before_and_after_listing_match_exact_ranges() {
	source := [
		'import palette as ink',
		'const color = ink.rgb(4, 5, 6)',
		'const text = r"#f80"',
	].join('\n')
	selected := Color{1, 0, 1, 0.2}
	expected := {
		'ink.rgb(4, 5, 6)': ['ink.rgba(255, 0, 255, 51)']
		'#f80':             ['#f0f3', '#ff00ff33']
		'4, 5':             []string{}
	}
	snapshot := Snapshot.new(source)!
	for sample, labels in expected {
		mut client := color_workspace(source)!
		at := source.index(sample)?
		range := snapshot.range(at, at + sample.len, .utf16)!
		query := ColorRequest{color_document, range, selected}
		cold := query.presentations(mut client)!
		assert cold.map(it.label) == labels
		assert cold.all(it.text_edit.range == range)
		args := json2.encode(color_params)
		rows := client.result[[]ColorInformation](list_colors, args)!
		assert rows.len == 2
		assert query.presentations(mut client)! == cold
	}
}

fn test_color_detection_ignores_nonliteral_or_shadowed_expressions() {
	source := [
		'module main',
		'import other as gg',
		'import palette as ink',
		'fn work(ink Brush) {',
		'  print(ink.rgb(1, 2, 3))',
		'  print(gg.hex(0xff0000))',
		'}',
		'fn main() {',
		'  print(ink.rgb(1, 2, x))',
		'  print(ink.rgb(256, 1, 2))',
		'  print(ink.rgba(1, 2, 3))',
		'  print(ink.Color{ r: 1, r: 2 })',
		'  print(ink.Color{ ...other })',
		'  print(0xff00ff)',
		'  print("a#fff")',
		'  print("#12345")',
		'  print("#abcdeg")',
		r'  print("#abc${value}")',
		r'  print("${value}#abc")',
		'  // ink.rgb(1, 2, 3) "#fff"',
		'  print(ink.hex(0xCC123456))',
		'}',
	].join('\n')
	mut client := color_workspace(source)!
	params := json2.encode(color_params)
	items := client.result[[]ColorInformation](list_colors, params)!
	assert items.len == 1
	assert items[0].color == Color{18 / 255.0, 52 / 255.0, 86 / 255.0, 1}
	range := items[0].range
	input := ColorRequest{color_document, range, items[0].color}
	choices := input.presentations(mut client)!
	assert choices[0].label == 'ink.hex(0xCC123456)'
	client.store.change(color_uri, 2, [Edit{range, '123'}], .utf16)!
	assert input.presentations(mut client)!.len == 0
}

fn test_script_colors_follow_top_level_and_closure_bindings() {
	source := [
		'import palette as ink',
		'print(ink.rgb(1, 2, 3))',
		'run(fn () { print(ink.rgb(4, 5, 6)) })',
		'run(fn (ink Brush) { print(ink.rgb(7, 8, 9)) })',
		'ink := Brush{}',
		'print(ink.rgb(10, 11, 12))',
	].join('\n')
	mut client := color_workspace(source)!
	params := json2.encode(color_params)
	items := client.result[[]ColorInformation](list_colors, params)!
	assert items.map(it.range.start.line) == [1, 2]
}

fn test_colors_follow_the_visible_type_and_field_defaults_after_edits() {
	source := "import palette { Color }\nconst c = Color{}\nconst s = '#fff'"
	mut client := color_workspace(source)!
	args := json2.encode(color_params)
	rows := client.result[[]ColorInformation](list_colors, args)!
	assert rows.map(it.color.alpha) == [1.0, 1.0]
	revised := palette_source.replace('a u8 = 255', 'a u8 = 17')
	client.open(palette_uri, 1, revised)!
	changed := client.result[[]ColorInformation](list_colors, args)!
	assert changed.map(it.color.alpha) == [17 / 255.0, 1.0]
	wrong := revised.replace('r u8 g u8', 'r int g u8')
	client.store.change(palette_uri, 2, [Edit{ text: wrong }], .utf16)!
	valid := client.result[[]ColorInformation](list_colors, args)!
	assert valid == changed[1..]
}

fn test_transparent_edits_require_a_matching_visible_constructor() {
	source := 'import palette as ink\nconst sample = ink.rgb(1, 2, 3)'
	mut client := color_workspace(source)!
	args := json2.encode(color_params)
	items := client.result[[]ColorInformation](list_colors, args)!
	assert items.len == 1
	query := ColorRequest{color_document, items[0].range, Color{1, 0, 0, 0}}
	choices := query.presentations(mut client)!
	assert choices[0].label == 'ink.rgba(255, 0, 0, 0)'
	old := 'a u8) Color { return Color{r,g,b,a} }'
	changed := palette_source.replace(old, "a u8) string { return '' }")
	client.open(palette_uri, 1, changed)!
	assert query.presentations(mut client)!.len == 0
}

fn test_unresolved_imports_keep_only_literal_colors() {
	source := "import gg\nconst c = gg.rgb(1, 2, 3)\nconst s = '#123456'"
	mut client := Client.start('utf-16')!
	client.open(color_uri, 1, source)!
	args := json2.encode(color_params)
	rows := client.result[[]ColorInformation](list_colors, args)!
	assert rows.map(it.range.start.line) == [2]
}

fn test_color_requests_validate_channels_and_range() {
	mut client := Client.start('utf-16')!
	client.open(color_uri, 1, 'const c = "😀"')!
	range := Range{Position{0, 0}, Position{0, 1}}
	point := json2.encode(range)
	document := json2.encode(color_document)
	fields := '"textDocument":${document},"range":${point}'
	for red in ['-0.1', '1.1', '1e999', '"0"', 'null', 'true'] {
		color := '{"red":${red},"green":0,"blue":0,"alpha":1}'
		params := '{${fields},"color":${color}}'
		response := client.request(present_color, params)!
		assert (response.outcome as RemoteError).code == -32602, red
	}
	missing := '{${fields},"color":{"red":0,"green":0,"blue":0}}'
	response := client.request(present_color, missing)!
	assert (response.outcome as RemoteError).code == -32602
	valid := Color{0, 0, 0, 1}
	split := Range{Position{0, 12}, Position{0, 13}}
	reversed := Range{range.end, range.start}
	for span in [split, reversed] {
		request := ColorRequest{color_document, span, valid}
		failed := client.request(present_color, json2.encode(request))!
		assert (failed.outcome as RemoteError).code == -32602
	}
}
