module text

import strings

type CrlfOutput = string

fn (out CrlfOutput) after_line(body string) ?CrlfOutput {
	if !out.starts_with(body) { return none }
	mut end := body.len
	if (out[end] or { return none }) == `\r` { end++ }
	if (out[end] or { return none }) != `\n` { return none }
	return CrlfOutput(out.substr_unsafe(end + 1, out.len))
}

fn (out CrlfOutput) before_line(body string) ?CrlfOutput {
	if !out.ends_with(body) { return none }
	lf := out.len - body.len - 1
	if lf < 0 || out[lf] != `\n` { return none }
	end := lf - int(lf > 0 && out[lf - 1] == `\r`)
	return CrlfOutput(out.substr_unsafe(0, end))
}

fn (out CrlfOutput) render() string {
	mut start := 0
	mut text := strings.Builder{}
	for at, byte in out {
		if byte != `\n` { continue }
		if at > 0 && out[at - 1] == `\r` { continue }
		if start == 0 {
			text.ensure_cap(out.len + out.count('\n') + 1)
		}
		text.write_string2(out.substr_unsafe(start, at), '\r\n')
		start = at + 1
	}
	if start == 0 { return out }
	text.write_string(out.substr_unsafe(start, out.len))
	return text.str()
}

pub fn (s &Snapshot) formatted_edit(output string) !Replacement {
	if output == s.content { return Replacement{} }
	mut last := s.line_count() - 1
	if last == 0 { return s.replacement(output, 0) }
	mut rest := CrlfOutput(output)
	mut first := 0
	for row in 0 .. last {
		lf := s.line(row + 1) - 1
		if !s.inside_crlf(lf) { return s.replacement(output, 0) }
		if row != first { continue }
		body := s.content.substr_unsafe(s.line(row), lf - 1)
		rest = rest.after_line(body) or { continue }
		first++
	}
	for first < last {
		body := s.content.substr_unsafe(s.line(last), s.line_end(last))
		rest = rest.before_line(body) or { break }
		last--
	}
	base := s.line(first)
	before := Source{s.content.substr_unsafe(base, s.line_end(last))}
	if before.content == rest { return Replacement{} }
	return before.replacement(rest.render(), base)
}
