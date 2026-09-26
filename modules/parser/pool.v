module parser

import modules.syntax { Marker }

struct Pool[T] {
mut:
	items []T
}

struct Machine {
mut:
	order                 []Dispatch
	receptions            []Reception
	markers               Pool[Invocation[Marker]]
	checkpoints           Pool[Invocation[Checkpoint]]
	nodes                 Pool[Invocation[Node]]
	expressions           Pool[Invocation[Expression]]
	values                Pool[Invocation[Values]]
	statements            Pool[Invocation[Statement]]
	types                 Pool[Invocation[TypeList]]
	modes                 Pool[Invocation[TypeMode]]
	scoped                Pool[Invocation[Scoped]]
	scopes                Pool[Invocation[Scope]]
	delimited             Pool[Invocation[Delimited]]
	sequences             Pool[Repetition[Node]]
	scoped_sequences      Pool[Repetition[Scoped]]
	type_sequences        Pool[Repetition[TypeList]]
	operands              Pool[Invocation[TypeOperand]]
	functions             Pool[Invocation[Function]]
	flags                 Pool[Invocation[bool]]
	markers_receivers     Pool[Receiver[Marker]]
	expressions_receivers Pool[Receiver[Expression]]
	flags_receivers       Pool[Receiver[bool]]
	marker_deliveries     Pool[Delivery[Marker]]
	expression_deliveries Pool[Delivery[Expression]]
	flag_deliveries       Pool[Delivery[bool]]
}

fn (mut m Machine) pool[T]() &Pool[T] {
	$if T is Invocation[syntax.Marker] {
		return &m.markers
	} $else $if T is Invocation[Checkpoint] {
		return &m.checkpoints
	} $else $if T is Invocation[Node] {
		return &m.nodes
	} $else $if T is Invocation[Expression] {
		return &m.expressions
	} $else $if T is Invocation[Values] {
		return &m.values
	} $else $if T is Invocation[Statement] {
		return &m.statements
	} $else $if T is Invocation[TypeList] {
		return &m.types
	} $else $if T is Invocation[TypeMode] {
		return &m.modes
	} $else $if T is Invocation[Scoped] {
		return &m.scoped
	} $else $if T is Invocation[Scope] {
		return &m.scopes
	} $else $if T is Invocation[Delimited] {
		return &m.delimited
	} $else $if T is Repetition[Node] {
		return &m.sequences
	} $else $if T is Repetition[Scoped] {
		return &m.scoped_sequences
	} $else $if T is Repetition[TypeList] {
		return &m.type_sequences
	} $else $if T is Invocation[TypeOperand] {
		return &m.operands
	} $else $if T is Invocation[Function] {
		return &m.functions
	} $else $if T is Invocation[bool] {
		return &m.flags
	} $else $if T is Receiver[syntax.Marker] {
		return &m.markers_receivers
	} $else $if T is Receiver[Expression] {
		return &m.expressions_receivers
	} $else $if T is Receiver[bool] {
		return &m.flags_receivers
	} $else $if T is Delivery[syntax.Marker] {
		return &m.marker_deliveries
	} $else $if T is Delivery[Expression] {
		return &m.expression_deliveries
	} $else $if T is Delivery[bool] {
		return &m.flag_deliveries
	} $else {
		$compile_error('unsupported parser frame')
	}
}
