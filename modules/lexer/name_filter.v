module lexer

import math.bits
import modules.text { Source }
import modules.task { Control }

@[noinit]
pub struct Pattern {
	prefix []int
pub:
	fragments NameFragments
	text      string
}

pub fn Pattern.folded(name string) Pattern {
	value := name.to_lower_ascii()
	mut prefix := []int{len: value.len}
	mut matched := 0
	for cursor in 1 .. value.len {
		byte := value[cursor]
		for matched > 0 && byte != value[matched] {
			matched = prefix[matched - 1]
		}
		matched += int(byte == value[matched])
		prefix[cursor] = matched
	}
	fragments := NameMatch.substring.fragments(value)
	return Pattern{prefix, fragments, value}
}

pub fn (p &Pattern) contains(content string) bool {
	if content.len < p.text.len { return false }
	if content.contains(p.text) {
		return true
	}
	mut matched := 0
	for value in content {
		byte := value + u8(value.is_capital()) * (`a` - `A`)
		for matched > 0 && byte != p.text[matched] {
			matched = p.prefix[matched - 1]
		}
		matched += int(byte == p.text[matched])
		if matched == p.text.len {
			return true
		}
	}
	return false
}

pub fn (q &Pattern) may_match_source(content string, control Control) !bool {
	control.check()!
	if q.fragments.keys.len == 0 {
		return true
	}
	mut start := 0
	stride := int_max(4096, q.text.len)
	for start < content.len {
		control.check()!
		end := int_min(start + stride + q.text.len, content.len)
		part := content.substr_unsafe(start, end)
		start += stride
		if q.contains(part) {
			return true
		}
	}
	control.check()!
	return false
}

const letter_bits = 6

const pair_mask = (1 << (2 * letter_bits)) - 1

const window_mask = (1 << (3 * letter_bits)) - 1

const bucket_bits = 10

const fragment_buckets = 1 << bucket_bits

pub enum NameMatch {
	substring
	identifier
}

pub fn (mode NameMatch) fragments(name string) NameFragments {
	if name.len < 2 { return NameFragments{} }
	for byte in name {
		if folded_bytes[byte] == 0 { return NameFragments{} }
	}
	limit := name.len * 2
	mut keys := []Fragment{cap: int_min(limit, fragment_buckets)}
	closed := mode == .identifier && !name[0].is_digit()
	mut scan := FragmentScan{ block: name, closed: closed }
	if limit <= fragment_buckets {
		for scan.advance() { keys << scan.key }
		return NameFragments{keys, name}
	}
	mut masks := [fragment_buckets]u64{}
	for scan.advance() {
		masks[scan.key.bucket] |= scan.key.mask
	}
	for slot, mask in masks {
		if mask != 0 { keys << Fragment{slot, mask} }
	}
	return NameFragments{keys, name}
}

@[noinit]
pub struct NameFragments {
	keys []Fragment
	name string
}

enum FilterLayout {
	fragments
	adjacent_pairs
}

@[noinit]
pub struct SourceFilter {
	words  []u64
	layout FilterLayout
}

@[direct_array_access]
pub fn SourceFilter.new(content string, control Control) !SourceFilter {
	control.check()!
	source := Source.new(content)!
	header := Lexed.after_module(source.content)
	body := content.substr_unsafe(header, content.len)
	if body.len <= 64 {
		mut mask := u64(0)
		mut scan := FragmentScan{ block: body, closed: true }
		for scan.advance() { mask |= scan.key.mask }
		return SourceFilter{ words: [mask] }
	}
	mut present := [fragment_buckets]u64{}
	mut word := WordWindow(0)
	mut begin := 0
	for begin < body.len {
		control.check()!
		end := begin + int_min(4096, body.len - begin)
		block := body.substr_unsafe(begin, end)
		word = word.fill(block, mut present)
		begin = end
	}
	control.check()!
	word.fill('\0', mut present)
	return SourceFilter.fold(&present) or {
		mut pairs := PairMask{}
		pairs.include(body, 0)
		pairs.snapshot()
	}
}

fn SourceFilter.fold(present &[fragment_buckets]u64) ?SourceFilter {
	mut count := 0
	for slot in 0 .. fragment_buckets {
		count += bits.ones_count_64(present[slot])
	}
	if count == 0 { return SourceFilter{} }
	if count == fragment_buckets * 64 { return none }
	width := int_min(1 + (count - 1) / 32, fragment_buckets)
	mut folded := []u64{len: width}
	for slot in 0 .. fragment_buckets {
		folded[(slot * width) >> bucket_bits] |= present[slot]
	}
	return SourceFilter{ words: folded }
}

pub fn (f &SourceFilter) may_contain(fragments &NameFragments) bool {
	words := f.words
	if f.layout == .adjacent_pairs {
		return f.contains_pairs(fragments.name)
	}
	if words.len == 0 { return fragments.keys.len == 0 }
	for key in fragments.keys {
		slot := (key.bucket * words.len) >> bucket_bits
		if words[slot] & key.mask != key.mask { return false }
	}
	return true
}

fn (f &SourceFilter) contains_pairs(name string) bool {
	mut left := u8(0)
	for byte in name {
		right := folded_bytes[byte]
		if left != 0 && f.words[left] & (u64(1) << right) == 0 {
			return false
		}
		left = right
	}
	return true
}

type PairMask = [64]u64

@[direct_array_access]
fn (mut pairs PairMask) include(content string, previous u8) {
	mut left := previous
	for byte in content {
		right := folded_bytes[byte]
		pairs[left] |= u64(1) << right
		left = right
	}
}

fn (pairs &PairMask) snapshot() SourceFilter {
	mut words := []u64{len: pairs.len}
	for i in 0 .. pairs.len {
		words[i] = pairs[i]
	}
	return SourceFilter{words, .adjacent_pairs}
}

pub struct FilterStream {
mut:
	present [fragment_buckets]u64
	word    WordWindow
	pairs   PairMask
}

fn (mut s FilterStream) record(content string) {
	s.pairs.include(content, u8(s.word & 63))
	s.word = s.word.fill(content, mut s.present)
}

pub fn (mut s FilterStream) consume(data string) !int {
	mut end := int_max(0, data.len - 1)
	for end > 0 && data.len - end < 4 {
		if data[end] & 0xc0 != 0x80 { break }
		end--
	}
	prefix := Source.new(data.substr_unsafe(0, end))!
	s.record(prefix.content)
	return end
}

pub fn (mut s FilterStream) finish(tail string) !SourceFilter {
	source := Source.new(tail)!
	s.record(source.content)
	s.word.fill('\0', mut s.present)
	return SourceFilter.fold(&s.present) or {
		s.pairs.snapshot()
	}
}

type WordWindow = u32

fn WordWindow.alphabet() [256]u8 {
	mut table := [256]u8{}
	alphabet := 'abcdefghijklmnopqrstuvwxyz0123456789_'
	for i, byte in alphabet {
		table[byte] = u8(i + 1)
		if byte.is_letter() { table[byte - 32] = table[byte] }
	}
	return table
}

@[inline]
fn (word WordWindow) shift(code u8) WordWindow {
	return WordWindow((word & window_mask) << letter_bits | code)
}

@[inline]
fn (word WordWindow) ending() Fragment {
	hash := (u32(word) & pair_mask) * u32(0x9e3779b1)
	slot := int(hash >> (32 - bucket_bits))
	first := (u32(word) >> (2 * letter_bits)) & 63
	bit := hash >> 16
	pair := u64(1) << (bit & 63)
	triple := u64(1) << ((bit + first) & 63)
	return Fragment{slot, pair | triple}
}

@[inline]
fn (word WordWindow) full() Fragment {
	hash := u32(word) * u32(0x9e3779b1)
	slot := int(hash >> (32 - bucket_bits))
	return Fragment{slot, u64(1) << ((hash >> 12) & 63)}
}

@[direct_array_access]
fn (word WordWindow) fill(block string, mut present [fragment_buckets]u64) WordWindow {
	mut scan := FragmentScan{ block: block, tail: word }
	for scan.advance() {
		present[scan.key.bucket] |= scan.key.mask
	}
	return scan.tail
}

const folded_bytes = WordWindow.alphabet()

struct Fragment {
	bucket int
	mask   u64
}

struct FragmentScan {
	block  string
	closed bool
mut:
	offset  int
	tail    WordWindow
	pending WordWindow
	key     Fragment
}

@[direct_array_access; inline]
fn (mut s FragmentScan) advance() bool {
	if s.pending != 0 {
		s.key = s.pending.full()
		s.pending = WordWindow(0)
		return true
	}
	for s.offset < s.block.len + int(s.closed) {
		byte := if s.offset < s.block.len { s.block[s.offset] } else { u8(0) }
		code := folded_bytes[byte]
		s.offset++
		next := s.tail.shift(code)
		s.tail = if code == 0 { WordWindow(0) } else { next }
		if next < 64 { continue }
		s.key = next.ending()
		if next > window_mask { s.pending = next }
		return true
	}
	return false
}
