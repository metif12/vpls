module analysis

import modules.ast { KeyValue, NamePath }
import modules.hir { Body, NameScope, Span, SymbolId, TypeHint }
import modules.resolve { Definition }
import modules.lexer { Identifier }
import modules.syntax { Element, Walk }
import modules.vfs { FileId }
import modules.text { Replacement, Replacements }
import strconv

struct ColorBindings {
	Source
	project &Project
mut:
	regions Walk
	script  ?&Body
	layouts map[string]?ColorLayout
}

struct ColorLayout {
	symbol   SymbolId
	defaults Rgba8
}

fn (mut d ColorBindings) body(site ColorLiteral) ?&Body {
	span := site.selection
	index := d.index()
	control := d.project.world.control
	owner := index.owner(span) or {
		if script := d.script { return script }
		root := site.call?.name.tree.root()
		d.script = index.script(root, control)
		return d.script
	}
	query := d.prepare_body(owner.body, mut d.regions, control) or {
		return none
	}
	region := query.region
	if body := Body.at(region.bodies, owner.item) { return body }
	return region.enclosing(span)
}

fn (p &Project) named(file FileId, alias string, name string) ?Declaration {
	found := p.world.lookup(file, name, alias)
	if found !is Definition { return none }
	return p.declared(found.id)
}

fn (mut d ColorBindings) bind(site ColorLiteral, alpha u8) ?ColorLiteral {
	call := site.call or { return site }
	name := call.name.borrowed_text()
	root := if call.alias == '' { name } else { call.alias }
	start := site.selection.start
	head := Span{start, start + call.open}.text(d.view.text.content)
	if head !in d.layouts {
		d.layouts[head] = d.resolve(call.alias, name, call.form)
	}
	layout := d.layouts[head] or { return none }
	body := d.body(site)?
	reference := body.reference_sites.at(site.selection.start)?
	scope := body.names_at(reference.id)
	if scope.visible(Identifier.unescape(root)) != none { return none }
	if call.form.arity != 0 {
		if alpha == 255 || call.form.alpha == '' { return site }
		method := d.promotion(call, layout.symbol, scope)?
		bound := &ColorConstructor{ ...call, promotion: method }
		return ColorLiteral{ ...site, call: bound }
	}
	mut value := site.value
	for channel, span in call.slots {
		if span.end == 0 { value[channel] = layout.defaults[channel] }
	}
	return ColorLiteral{ ...site, value: value }
}

fn (d &ColorBindings) promotion(call &ColorConstructor, target SymbolId,
	scope NameScope) ?string {
	method := call.form.alpha
	mut aliases := [call.alias]
	if call.alias == '' {
		surface := d.index().surface
		selected := surface.selected[call.name.borrowed_text()]
		for slot in selected { aliases << surface.imports[slot].alias }
	}
	for alias in aliases {
		binding := if alias == '' { method } else { alias }
		if scope.visible(Identifier.unescape(binding)) != none { continue }
		layout := d.resolve(alias, method, color_forms[method]) or { continue }
		if layout.symbol != target { continue }
		if alias == call.alias { return method }
		return Identifier.escape(alias) + '.' + method
	}
	return none
}

fn (d &ColorBindings) resolve(alias string, name string,
	form ColorForm) ?ColorLayout {
	p := d.project
	decl := p.named(d.view.id, alias, name)?
	if form.arity == 0 { return decl.color_fields() }
	item := decl.item
	if form.arity != item.formals.len { return none }
	if item.kind != .function_declaration { return none }
	header := decl.origin.signature.text(decl.source.view.text.content)
	primitive := form.channel.str()
	for slot, arg in item.formals {
		label := decl.origin.formals[slot].name.text(header)
		channel := channel_names[slot]
		if form.channel != .u32 && label != channel { return none }
		typ := arg.typ?
		if arg.passing != .value || typ.qualifier != '' { return none }
		if typ.shape != hir.nominal_shape { return none }
		if typ.name == primitive { continue }
		if form.channel != .f64 { return none }
		if typ.name == 'f32' { continue }
		if typ.name !in item.parameters?.names { return none }
	}
	result := item.typ[TypeHint]()?
	if result.shape != hir.nominal_shape { return none }
	record := p.named(decl.source.view.id, result.qualifier, result.name)?
	return record.color_fields()
}

fn (record Declaration) color_fields() ?ColorLayout {
	if record.item.kind != .struct_declaration { return none }
	index := record.source.index()
	tree := record.source.queries.syntax.tree
	mut fields := tree.walk()
	mut value := Rgba8{}
	mut count := 0
	for slot in index.children(record.symbol.owner.ordinal - 1) {
		field := index.surface.items[slot]
		if count == 4 || field.kind != .field_declaration { return none }
		if field.names.len != 1 { return none }
		if field.names[0] != channel_names[count] { return none }
		typ := field.typ[TypeHint]()?
		if typ.name != 'u8' || typ.qualifier != '' { return none }
		if typ.shape != hir.nominal_shape { return none }
		origin := index.surface.origins[slot]
		node := fields.at_offset(origin.range.start, field.kind)?
		value[count] = Rgba8.field_default(node)?
		count++
	}
	if count != value.len { return none }
	return ColorLayout{record.symbol, value}
}

fn Rgba8.field_default(node Element) ?u8 {
	mut init := node.after(.assign) or { return 0 }
	literal := init.node()?
	span := Span{literal.start, literal.trimmed_end()}
	return u8(ChannelType.u8.number(span.text(node.tree.source))?)
}

enum ChannelType {
	u8
	f64
	u32
}

struct ColorForm {
	arity   int
	channel ChannelType
	alpha   string
}

const channel_names = ['r', 'g', 'b', 'a']!

const color_forms = {
	'rgb':   ColorForm{3, .u8, 'rgba'}
	'rgba':  ColorForm{4, .u8, ''}
	'frgb':  ColorForm{3, .f64, 'frgba'}
	'frgba': ColorForm{4, .f64, ''}
	'hex':   ColorForm{1, .u32, 'rgba'}
}

struct ColorConstructor {
	form      ColorForm
	name      Element
	alias     string
	promotion ?string
	slots     [4]Span
	open      int
}

fn (form ColorForm) component(node Element, ordinal int) ?(int, Span) {
	if node.kind != .field_initializer {
		if form.arity == 0 { return none }
		return ordinal, Span{node.start, node.trimmed_end()}
	}
	if form.arity != 0 { return none }
	value := node.children().only_node()?
	span := Span{value.start, value.trimmed_end()}
	if span.start == node.start { return ordinal, span }
	key := KeyValue.read(node, .field_initializer)?.key.borrowed_text()
	slot := channel_names.index(key)
	return if slot < 0 { none } else { slot, span }
}

fn (channel ChannelType) number(word string) ?u32 {
	if word.len == 0 { return none }
	first := word[0]
	if !first.is_digit() && first !in [`-`, `+`, `.`] { return none }
	if channel == .f64 {
		if !first.is_digit() && !word.contains_any('0123456789') { return none }
		value := strconv.atof64(word) or { return none }
		return u32(f64_max(0, f64_min(1, value)) * 255.0)
	}
	width := if channel == .u32 { 32 } else { 8 }
	value := strconv.parse_uint(word, 0, width) or { return none }
	return u32(value)
}

fn (form ColorForm) read(path NamePath, mut parts Walk) ?ColorLiteral {
	name := path.terminal()
	base := path.root.start
	alias := if name.start == base { '' } else { path.root.borrowed_text() }
	first := parts.part()?
	close := first.token.closer()?
	mut slots := [4]Span{}
	mut value := Rgba8.rgb(0)
	mut count := 0
	mut named := false
	mut part := parts.part()?
	for part.token != close {
		if count >= slots.len { return none }
		slot, span := form.component(part, count)?
		keyed := part.start != span.start
		if count > 0 && named != keyed { return none }
		if slots[slot].end != 0 { return none }
		number := form.channel.number(span.text(part.tree.source))?
		slots[slot] = Span{span.start - base, span.end - base}
		value[slot] = u8(number)
		if form.channel == .u32 { value = Rgba8.rgb(number) }
		named = keyed
		count++
		part = parts.part()?
		if part.token == .comma { part = parts.part()? }
	}
	if form.arity != 0 && count != form.arity { return none }
	if form.arity == 0 && !named && count !in [0, 4] { return none }
	call := &ColorConstructor{form, name, alias, none, slots, first.end - base}
	return ColorLiteral{call, Span{base, part.end}, value}
}

fn (c &ColorConstructor) edits(site ColorLiteral, rgba Rgba8) ?Replacements {
	mut changes := Replacements{}
	promote := rgba[3] != 255 && c.form.alpha != ''
	if promote {
		base := site.selection.start
		start, end := c.name.start - base, c.name.end - base
		changes << Replacement{start, end, c.promotion?}
	}
	if c.form.channel == .u32 {
		channels := rgba.packed_argument(promote)
		span := c.slots[0]
		changes << Replacement{span.start, span.end, channels}
		return changes
	}
	mut fields := []string{}
	channels := if promote { 3 } else { 4 }
	for slot, byte in rgba[..channels] {
		if site.value[slot] == byte { continue }
		span := c.slots[slot]
		word := c.form.channel.spelling(byte)
		if span.end == 0 {
			fields << channel_names[slot] + ': ' + word
			continue
		}
		changes << Replacement{span.start, span.end, word}
	}
	if promote {
		end := c.slots[2].end
		word := c.form.channel.spelling(rgba[3])
		changes << Replacement{end, end, ', ' + word}
		return changes
	}
	if fields.len > 0 {
		if c.slots.any(it.end > 0) { fields << '' }
		source := site.selection.text(c.name.tree.source)
		mut prefix := fields.join(', ')
		if source[c.open].is_space() { prefix = prefix.trim_right(' ') }
		changes << Replacement{c.open, c.open, prefix}
	}
	changes.sort(a.start < b.start)
	return changes
}

fn (rgba Rgba8) packed_argument(promote bool) string {
	if promote { return rgba[..].map(it.str()).join(', ') }
	return '0x' + rgba[..3].hex()
}

fn (channel ChannelType) spelling(byte u8) string {
	return if channel == .f64 { (byte / 255.0).str() } else { byte.str() }
}
