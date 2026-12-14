module text

import strings

type CrlfOutput = string

fn (out CrlfOutput) after_line(body string) ?CrlfOutput {
	mut end := body.len
	if end >= out.len || !out.starts_with(body) { return none }
	if out[end] == `\r` { end++ }
	if end >= out.len || out[end] != `\n` { return none }
	return CrlfOutput(out.substr_unsafe(end + 1, out.len))
}

fn (out CrlfOutput) before_line(body string) ?CrlfOutput {
	if !out.ends_with(body) { return none }
	lf := out.len - body.len - 1
	if lf < 0 || out[lf] != `\n` { return none }
	end := lf - int(lf > 0 && out[lf - 1] == `\r`)
	return CrlfOutput(out.substr_unsafe(0, end))
}

pub enum LineEndings {
	verbatim
	crlf
}

pub fn (e LineEndings) replacement(old string, raw string,
	start int) !Replacement {
	if e == .verbatim { return Replacement.between(old, raw, start) }
	mut out := strings.Builder{}
	mut from := 0
	for at, byte in raw {
		if byte != `\n` || (at > 0 && raw[at - 1] == `\r`) { continue }
		if from == 0 { out.ensure_cap(raw.len + raw.count('\n')) }
		out.write_string2(raw.substr_unsafe(from, at), '\r\n')
		from = at + 1
	}
	if from == 0 { return Replacement.between(old, raw, start) }
	out.write_string(raw.substr_unsafe(from, raw.len))
	return Replacement.between(old, out.str(), start)
}

pub struct FormattedEdit {
	Replacement
pub:
	endings LineEndings
}

pub fn FormattedEdit.between(s &Snapshot, output string) !FormattedEdit {
	if output == s.content {
		return FormattedEdit{ Replacement: Replacement{0, 0, ''} }
	}
	mut last := s.line_count() - 1
	mut rest := CrlfOutput(output)
	mut first, mut base := 0, 0
	for row in 0 .. last {
		lf := s.line(row + 1) - 1
		if !s.inside_crlf(lf) {
			edit := Replacement.between(s.content, output, 0)!
			return FormattedEdit{ Replacement: edit }
		}
		if row != first { continue }
		body := s.content.substr_unsafe(base, lf - 1)
		rest = rest.after_line(body) or { continue }
		base = lf + 1
		first++
	}
	for first < last {
		body := s.content.substr_unsafe(s.line(last), s.line_end(last))
		rest = rest.before_line(body) or { break }
		last--
	}
	before := s.content.substr_unsafe(base, s.line_end(last))
	endings := if s.line_count() > 1 { LineEndings.crlf } else { .verbatim }
	edit := endings.replacement(before, rest, base)!
	return FormattedEdit{edit, endings}
}
