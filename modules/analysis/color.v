module analysis

import modules.hir { NameSite, Span }
import modules.ast { NamePath }
import modules.syntax { Element }
import modules.task { Control }
import modules.vfs { FileId, View }
import strconv

pub type Rgba8 = [4]u8

fn Rgba8.rgb(packed u32) Rgba8 {
	return Rgba8([u8(packed >> 16), u8(packed >> 8), u8(packed), 255]!)
}

pub struct ColorLiteral {
pub:
	call      ?&ColorConstructor
	selection Span
	value     Rgba8
}

fn ColorLiteral.hex(node Element) ?ColorLiteral {
	source := node.tree.source
	if node.end - node.start < 6 { return none }
	quote := node.start + int(source[node.start] == `r`)
	if source[quote] !in [`'`, `"`] { return none }
	start := quote + 1
	if source[start] != `#` { return none }
	end := node.trimmed_end() - 1
	width := end - start - 1
	if width !in [3, 4, 6, 8] { return none }
	if source[quote] != source[end] { return none }
	stride := if width < 6 { 1 } else { 2 }
	mut value := Rgba8.rgb(0)
	for slot in 0 .. width / stride {
		at := start + 1 + slot * stride
		word := source.substr_unsafe(at, at + stride)
		channel := strconv.parse_uint(word, 16, 8) or { return none }
		value[slot] = u8(if stride == 1 { channel * 17 } else { channel })
	}
	return ColorLiteral{none, Span{start, end}, value}
}

fn (value Rgba8) spellings(sample string) []string {
	alpha := sample.len in [5, 9] || value[3] != 255
	mut digits := value[..3 + int(alpha)].hex()
	if sample.contains_any('ABCDEF') { digits = digits.to_upper_ascii() }
	full := '#' + digits
	mut short := [5]u8{}
	short[0] = `#`
	for slot in 0 .. digits.len / 2 {
		at := slot * 2
		if digits[at] != digits[at + 1] { return [full] }
		short[slot + 1] = digits[at]
	}
	compact := short[..digits.len / 2 + 1].bytestr()
	return if sample.len <= 5 { [compact, full] } else { [full, compact] }
}

pub fn (c ColorLiteral) presentations(value Rgba8, source string) []string {
	original := c.selection.text(source)
	call := c.call or { return value.spellings(original) }
	if value == c.value { return [original] }
	edits := call.edits(c, value) or { return [] }
	return [edits.apply(original) or { return [] }]
}

pub struct ColorSelection {
pub:
	span  Span
	alpha u8
}

pub struct ColorIndex {
	selection ?ColorSelection
pub:
	items        []ColorLiteral
	constructors int
}

fn (target ColorSelection) locate(file File, control Control) !ColorIndex {
	mut walk := file.syntax.tree.root().children()
	range := target.span
	for step := 0; ; step++ {
		control.poll(step)!
		node := walk.enclosing(range.start, range.end) or { break }
		site := ColorLiteral.read(node) or { continue }
		if site.selection != range { break }
		return ColorIndex{target, [site], int(site.call != none)}
	}
	return ColorIndex{}
}

fn (file File) color_index(control Control) !ColorIndex {
	mut walk := file.syntax.tree.walk()
	mut items := []ColorLiteral{}
	mut constructors := 0
	for step := 0; ; step++ {
		control.poll(step)!
		node := walk.node() or { break }
		site := ColorLiteral.read(node) or { continue }
		items << site
		constructors += int(site.call != none)
		walk.skip_children(node)
	}
	return ColorIndex{none, items, constructors}
}

fn (index ColorIndex) within(target ColorSelection) ColorIndex {
	range := target.span
	slot := NameSite.first_at(index.items, range.start)
	site := index.items[slot] or { return ColorIndex{} }
	if site.selection != range { return ColorIndex{} }
	items := index.items[slot..slot + 1]
	return ColorIndex{target, items, int(site.call != none)}
}

pub fn (mut d Files) colors(view View, target ?ColorSelection) !ColorIndex {
	mut memo := d.input(view)
	if ready := memo.value.colors {
		range := target or { return ready }
		return ready.within(range)
	}
	mut index := ColorIndex{}
	if view.text.content.contains_any('#({') {
		file := d.parse_cached(mut memo, .file)!
		if range := target { return range.locate(file, d.Control) }
		index = file.color_index(d.Control)!
	}
	memo.value.colors = index
	memo.changed()
	return index
}

fn ColorLiteral.read(node Element) ?ColorLiteral {
	match node.kind {
		.literal, .string_expression { return ColorLiteral.hex(node) }
		.call_expression, .struct_expression {}
		else { return none }
	}
	mut parts := node.children()
	callee := parts.node()?
	path := NamePath.cast(callee)?
	if path.members.len > 1 { return none }
	if node.kind == .struct_expression {
		mut fields := parts.seek(.construction_body)?.children()
		return ColorForm{}.read(path, mut fields)
	}
	form := color_forms[path.terminal().borrowed_text()] or { return none }
	return form.read(path, mut parts)
}

struct FileColors {
	file  FileId
	items []ColorLiteral
}

pub fn (mut p Project) colors(file FileId, sites ColorIndex) ![]ColorLiteral {
	cached := p.file_colors
	if cached != none && cached.file == file && sites.selection == none {
		return cached.items
	}
	source := p.source(file) or { return error('color source missing') }
	regions := source.queries.syntax.tree.walk()
	mut query := ColorBindings{source, p, regions, none, {}}
	alpha := if target := sites.selection { target.alpha } else { u8(255) }
	mut items := []ColorLiteral{cap: sites.items.len}
	for slot, site in sites.items {
		p.world.control.poll(slot)!
		items << query.bind(site, alpha) or { continue }
	}
	p.world.control.poll(0)!
	if sites.selection == none { p.file_colors = FileColors{file, items} }
	return items
}
