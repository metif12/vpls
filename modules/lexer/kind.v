module lexer

@[attribute: 'value']
struct Punctuation {
	spelling string
}

pub enum Kind as u8 {
	eof
	invalid
	bom
	whitespace
	line_comment
	block_comment
	shebang
	directive
	identifier
	number
	character
	raw_string
	string_start
	string_text
	string_end
	interpolation_start
	interpolation_end
	left_paren             @[Punctuation: '(']
	right_paren            @[Punctuation: ')']
	left_bracket           @[Punctuation: '[']
	right_bracket          @[Punctuation: ']']
	left_brace             @[Punctuation: '{']
	right_brace            @[Punctuation: '}']
	comma                  @[Punctuation: ',']
	semicolon              @[Punctuation: ';']
	colon                  @[Punctuation: ':']
	dot                    @[Punctuation: '.']
	question               @[Punctuation: '?']
	hash                   @[Punctuation: '#']
	dollar                 @[Punctuation: '$']
	bit_not                @[Punctuation: '~']
	plus                   @[Punctuation: '+']
	minus                  @[Punctuation: '-']
	star                   @[Punctuation: '*']
	slash                  @[Punctuation: '/']
	percent                @[Punctuation: '%']
	ampersand              @[Punctuation: '&']
	pipe                   @[Punctuation: '|']
	caret                  @[Punctuation: '^']
	assign                 @[Punctuation: '=']
	bang                   @[Punctuation: '!']
	less                   @[Punctuation: '<']
	greater                @[Punctuation: '>']
	unsigned_shift_assign  @[Punctuation: '>>>=']
	unsigned_shift         @[Punctuation: '>>>']
	right_shift_assign     @[Punctuation: '>>=']
	left_shift_assign      @[Punctuation: '<<=']
	power_assign           @[Punctuation: '**=']
	ellipsis               @[Punctuation: '...']
	right_shift            @[Punctuation: '>>']
	left_shift             @[Punctuation: '<<']
	power                  @[Punctuation: '**']
	range                  @[Punctuation: '..']
	declare                @[Punctuation: ':=']
	equal                  @[Punctuation: '==']
	not_equal              @[Punctuation: '!=']
	less_equal             @[Punctuation: '<=']
	greater_equal          @[Punctuation: '>=']
	logical_and            @[Punctuation: '&&']
	logical_or             @[Punctuation: '||']
	logical_and_assign     @[Punctuation: '&&=']
	logical_or_assign      @[Punctuation: '||=']
	arrow                  @[Punctuation: '<-']
	increment              @[Punctuation: '++']
	decrement              @[Punctuation: '--']
	plus_assign            @[Punctuation: '+=']
	minus_assign           @[Punctuation: '-=']
	star_assign            @[Punctuation: '*=']
	slash_assign           @[Punctuation: '/=']
	percent_assign         @[Punctuation: '%=']
	and_assign             @[Punctuation: '&=']
	or_assign              @[Punctuation: '|=']
	xor_assign             @[Punctuation: '^=']
	attribute_start        @[Punctuation: '@[']
	gated_left_bracket     @[Punctuation: '#[']
	kw_as
	kw_asm
	kw_assert
	kw_atomic
	kw_break
	kw_const
	kw_continue
	kw_defer
	kw_dump
	kw_else
	kw_enum
	kw_false
	kw_fn
	kw_for
	kw_global
	kw_go
	kw_goto
	kw_if
	kw_import
	kw_in
	kw_interface
	kw_is
	kw_isreftype
	kw_likely
	kw_lock
	kw_match
	kw_module
	kw_mut
	kw_nil
	kw_none
	kw_offsetof
	kw_or
	kw_pub
	kw_return
	kw_rlock
	kw_select
	kw_shared
	kw_sizeof
	kw_spawn
	kw_static
	kw_struct
	kw_true
	kw_type
	kw_typeof
	kw_union
	kw_unlikely
	kw_unsafe
	kw_volatile
}

pub fn (k Kind) is_trivia() bool {
	return k in [.bom, .whitespace, .line_comment, .block_comment, .shebang]
}

pub fn (k Kind) is_keyword() bool {
	value := u8(k)
	return value >= u8(Kind.kw_as) && value <= u8(Kind.kw_volatile)
}

pub fn (k Kind) is_binding_name() bool {
	return k in [.identifier, .kw_shared, .kw_module, .kw_type]
}

pub fn (k Kind) is_word() bool {
	return k == .identifier || k.is_keyword()
}

fn Keyword.table() [256][]Keyword {
	mut buckets := [256][]Keyword{}
	$for entry in Kind.values {
		kind := Kind(entry.value)
		if kind.is_keyword() { kind.register_word(entry.name, mut buckets) }
	}
	return buckets
}

pub fn Kind.word(word string) Kind {
	if word.len == 0 { return .identifier }
	for entry in keyword_kinds[Keyword.bucket(word)] {
		if entry.word == word { return entry.kind }
	}
	return .identifier
}

pub fn (k Kind) is_bracket() bool {
	return k in [.left_bracket, .gated_left_bracket, .attribute_start]
}

pub fn (k Kind) continues_expression() bool {
	return match k {
		.kw_or, .dot, .logical_and, .logical_or, .pipe { true }
		.less, .less_equal, .greater, .greater_equal { true }
		.equal, .not_equal { true }
		.slash, .percent, .left_shift, .right_shift { true }
		.unsigned_shift, .caret { true }
		else { false }
	}
}

pub fn (token Kind) closer() ?Kind {
	return match token {
		.left_brace { Kind.right_brace }
		.left_paren { .right_paren }
		.left_bracket { .right_bracket }
		.attribute_start, .gated_left_bracket { .right_bracket }
		.string_start { .string_end }
		.interpolation_start { .interpolation_end }
		else { return none }
	}
}

pub fn (k Kind) description() string {
	label := operator_table.labels[int(k)]
	if label != '' { return label }
	return match k {
		.eof { 'end of file' }
		.interpolation_end { "'}'" }
		.string_end { 'closing quote' }
		.kw_fn { "'fn'" }
		.kw_in { "'in'" }
		else { k.str().replace('_', ' ') }
	}
}

struct Keyword {
	word string
	kind Kind
}

fn (kind Kind) register_word(spelling string, mut buckets [256][]Keyword) {
	word := match kind {
		.kw_global { '__global' }
		.kw_likely { '_likely_' }
		.kw_offsetof { '__offsetof' }
		.kw_unlikely { '_unlikely_' }
		else { spelling.all_after('kw_') }
	}
	buckets[Keyword.bucket(word)] << Keyword{word, kind}
}

@[inline]
fn Keyword.bucket(word string) int {
	first := int(word[0])
	last := word[word.len - 1]
	return (first * 31 + last * 7 + word.len) & max_u8
}

const keyword_kinds = Keyword.table()

type Transitions = [256]Kind

struct Operators {
mut:
	labels [256]string
	start  Transitions
	branch [256]int
	next   []Transitions
}

const operator_table = Operators.new()

fn Operators.new() Operators {
	mut symbols := {
		'@': Kind.identifier
		'#': Kind.directive
	}
	mut table := Operators{}
	$for value in Kind.values {
		kind := Kind(value.value)
		$for attr in value.attributes {
			table.register(kind, attr.name, attr.arg, mut symbols)
		}
	}
	for word, kind in symbols {
		last := word.len - 1
		if last == 0 {
			table.start[word[0]] = kind
			continue
		}
		prefix := symbols[word[..last]] or { panic('missing operator prefix') }
		slot := int(prefix)
		if table.branch[slot] == 0 {
			table.next << Transitions{}
			table.branch[slot] = table.next.len
		}
		table.next[table.branch[slot] - 1][word[last]] = kind
	}
	return table
}

fn (mut t Operators) register(kind Kind, attribute string, word string,
	mut symbols map[string]Kind) {
	if attribute != 'Punctuation' { return }
	symbols[word] = kind
	t.labels[int(kind)] = "'${word}'"
}
