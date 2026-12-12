module server

import modules.lsp { FileAnchor, TokenData }
import modules.vfs { FileId }
import modules.storage { CacheEntry }

struct TokenReport {
	FileAnchor
	result_id string
	data      TokenData
}

fn (r &TokenReport) cache_cost() uint {
	payload := r.data.text.len + r.result_id.len + 2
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
		c.remove(entry.value.file)
	}
}

fn (mut c TokenCache) store(key FileAnchor, data TokenData) TokenReport {
	c.clock++
	report := TokenReport{key, c.clock.str(), data}
	c.remove(key.file)
	cost := report.cache_cost()
	if cost <= c.budget {
		c.evict(cost)
		c.entries[key.file] = c.cache.insert(report, .evictable)
	}
	return report
}

fn (mut c TokenCache) lookup(file FileId) ?TokenReport {
	mut entry := c.entries[file] or { return none }
	entry.touch()
	return entry.value
}
