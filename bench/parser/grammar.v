module main

fn (b Benchmark) run_grammar() ! {
	source := 'struct Item[T] {\n@[required]\nvalue T\n}\n' +
		'fn work[T](value T) {\n' +
		' items := []Item[T]{len: 4, init: Item[T]{value: value}}\n' +
		' table := {"key": items}\n' +
		' $for field in T.fields {\n' +
		'  $if field.typ is string { emit(value.$(field.name)) }\n' +
		' }\n' +
		' rows := sql db { select from Item where id > 1 limit 8 }!\n' +
		' asm amd64 { mov rax, value ; =r (result) ; r (items[0]) }\n' +
		'}\n'
	b.parse_sample(source.repeat(1000), .file, true)!
	repository := 'interface Samples { data [4]f32 }\n' +
		'struct Pair {\n Duo[int, string]\n label string\n}\n' +
		'fn work[T Numeric](value T) {\n' +
		' data := []u8{cap: 8} @[freed]\n' +
		' first() second()\n' +
		' count := (bytes + size - 1)\n / size\n' +
		' decode[map[string]Item{}](text)\n}\n'
	b.parse_sample(repository.repeat(1000), .file, true)!
}
