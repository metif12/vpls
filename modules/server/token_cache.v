module server

import modules.lsp { SemanticTokens }
import modules.vfs { FileId }

struct TokenMemo {
	revision u64
	stamp    u64
	report   SemanticTokens
}

fn (m TokenMemo) cost() int {
	id := m.report.result_id or { '' }
	payload := m.report.data.cap * int(sizeof(u32)) + id.len + 1
	return payload + int(sizeof(TokenMemo))
}

struct TokenCache {
mut:
	entries map[FileId]TokenMemo
	bytes   int
	budget  int = 8 * 1024 * 1024
	clock   u64
}

pub fn (mut s Session) set_token_budget(bytes int) ! {
	if bytes < 0 {
		return error('negative semantic token cache budget')
	}
	s.documents.tokens.budget = bytes
	s.documents.tokens.evict(0)
}

fn (mut c TokenCache) clear() {
	c.entries = map[FileId]TokenMemo{}
	c.bytes = 0
}

fn (mut c TokenCache) remove(file FileId) {
	entry := c.entries[file] or { return }
	c.bytes -= entry.cost()
	c.entries[file] = TokenMemo{}
	c.entries.delete(file)
}

fn (mut c TokenCache) store(file FileId, revision u64,
	data []u32) SemanticTokens {
	c.clock++
	report := SemanticTokens{ result_id: c.clock.str(), data: data }
	memo := TokenMemo{revision, c.clock, report}
	c.remove(file)
	cost := memo.cost()
	if cost > c.budget {
		return report
	}
	c.evict(cost)
	c.entries[file] = memo
	c.bytes += cost
	return report
}

fn (mut c TokenCache) evict(incoming int) {
	for c.bytes + incoming > c.budget && c.entries.len > 0 {
		mut oldest := c.clock
		mut victim := FileId(0)
		for file, entry in c.entries {
			older := entry.stamp <= oldest
			oldest = if older { entry.stamp } else { oldest }
			victim = if older { file } else { victim }
		}
		c.remove(victim)
	}
}

fn (mut c TokenCache) current(file FileId, revision u64) ?SemanticTokens {
	entry := c.entries[file] or { return none }
	if entry.revision != revision {
		return none
	}
	c.clock++
	c.entries[file] = TokenMemo{ ...entry, stamp: c.clock }
	return entry.report
}
