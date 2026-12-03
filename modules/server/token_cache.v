module server

import modules.lsp { TokenData }
import modules.vfs { FileId }
import modules.rpc { Payload }
import modules.storage { CacheEntry }

struct TokenReport {
	key       FileId
	revision  u64
	result_id ?string
	data      TokenData
}

fn (r TokenReport) update(previous TokenReport, prior_id string) Payload {
	id := r.result_id or { return r.data.full(none) }
	if previous.result_id == ?string(prior_id) {
		return r.data.delta(id, previous.data)
	}
	return r.data.full(id)
}

fn (r &TokenReport) cache_cost() uint {
	id := r.result_id or { '' }
	payload := r.data.text.len + id.len + 2
	return uint(payload) + sizeof(CacheEntry[TokenReport])
}

struct TokenCache {
mut:
	entries map[FileId]&CacheEntry[TokenReport]
	cache   storage.Cache[TokenReport]
	budget  uint = 8 * 1024 * 1024
	clock   u64
}

fn (mut c TokenCache) remove(file FileId) {
	mut entry := c.entries[file] or { return }
	entry.remove()
	c.entries.delete(file)
}

fn (mut c TokenCache) evict(cost uint) {
	for c.cache.cost + cost > c.budget {
		entry := c.cache.oldest or { break }
		c.remove(entry.value.key)
	}
}

fn (mut c TokenCache) store(file FileId, revision u64,
	data TokenData) TokenReport {
	c.clock++
	report := TokenReport{file, revision, c.clock.str(), data}
	c.remove(file)
	cost := report.cache_cost()
	if cost <= c.budget {
		c.evict(cost)
		c.entries[file] = c.cache.insert(report)
	}
	return report
}

fn (mut c TokenCache) current(file FileId, revision u64) ?TokenReport {
	mut entry := c.entries[file] or { return none }
	if entry.value.revision != revision {
		return none
	}
	entry.touch()
	return entry.value
}
