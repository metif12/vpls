module project

import modules.lexer { Lexed }
import modules.parser { Parse }
import modules.syntax { Element }

type ManifestValue = []string | string

@[noinit]
pub struct Manifest {
pub:
	name         string   @[required]
	base_url     string   @[required]
	dependencies []string @[required]
}

pub fn Manifest.parse(source string) !Manifest {
	parsed := Parse.expression(Lexed.new(source))!
	if parsed.lexical.len > 0 || parsed.diagnostics.len > 0 {
		return error('invalid manifest syntax')
	}
	node := parsed.tree.root().lookup(.struct_expression) or {
		return error('expected Module manifest')
	}
	name := node.lookup(.name) or { return error('missing manifest name') }
	word := name.lookup(.token) or { return error('missing manifest name') }
	if word.text() != 'Module' {
		return error('expected Module manifest')
	}
	body := node.lookup(.construction_body) or {
		return error('missing manifest fields')
	}
	mut fields := map[string]ManifestValue{}
	mut children := body.children()
	for {
		field := children.node() or { break }
		Manifest.field(field, mut fields)!
	}
	return Manifest{
		name:         Manifest.scalar(fields, 'name')!
		base_url:     Manifest.scalar(fields, 'base_url')!
		dependencies: Manifest.dependencies(fields)!
	}
}

fn Manifest.field(node Element, mut fields map[string]ManifestValue) ! {
	if node.kind != .field_initializer {
		return error('expected manifest field')
	}
	mut children := node.children()
	key := children.next() or { return error('missing manifest key') }
	name := key.text()
	if key.token != .identifier || name in fields {
		return error('invalid or duplicate manifest field: ${name}')
	}
	value := children.node() or {
		return error('missing manifest value: ${name}')
	}
	fields[name] = Manifest.value(value) or {
		return error('${name}: expected literal string or string array')
	}
}

fn Manifest.value(node Element) ?ManifestValue {
	if node.kind == .string_expression {
		return Manifest.string_value(node)
	}
	if node.kind != .array_literal {
		return none
	}
	mut values := []string{}
	mut children := node.children()
	for {
		child := children.node() or { break }
		values << Manifest.string_value(child)?
	}
	return values
}

fn Manifest.string_value(node Element) ?string {
	if node.kind != .string_expression {
		return none
	}
	mut tokens := node.walk()
	opening := tokens.token()?
	mut close := tokens.token()?
	if close.token == .string_text {
		close = tokens.token()?
	}
	if opening.token != .string_start || close.token != .string_end {
		return none
	}
	return node.tree.source[opening.end..close.start]
}

fn Manifest.scalar(fields map[string]ManifestValue, key string) !string {
	value := fields[key] or { return '' }
	if value is string {
		return value
	}
	return error('manifest ${key} must be a string')
}

fn Manifest.dependencies(fields map[string]ManifestValue) ![]string {
	value := fields['dependencies'] or { return []string{} }
	if value is []string {
		return value
	}
	return error('manifest dependencies must be a string array')
}
