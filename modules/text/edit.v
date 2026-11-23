module text

@[noinit]
pub struct Change {
pub:
	start  int
	before int
	after  int
}

pub fn Change.between(before string, after string) Change {
	limit := int_min(before.len, after.len)
	start := Change.common(before, after, limit, false)
	shared := Change.common(before, after, limit - start, true)
	return Change{start, before.len - shared, after.len - shared}
}

fn Change.common(before string, after string, limit int, suffix bool) int {
	mut matched, mut end := 0, limit
	for matched < end {
		middle := matched + (end - matched + 1) / 2
		left := if suffix { before.len - middle } else { matched }
		right := if suffix { after.len - middle } else { matched }
		width := middle - matched
		part := after.substr_unsafe(right, right + width)
		equal := before.substr_unsafe(left, left + width) == part
		if equal {
			matched = middle
		} else {
			end = middle - 1
		}
	}
	return matched
}
