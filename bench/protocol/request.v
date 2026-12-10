module main

import modules.server { Session }
import modules.rpc { Request, Response }

fn (b Benchmark) request_sample(mut session Session,
	request Request, name string) {
	mut sampling := Sampling{ batch: b }
	mut checksum := 0
	for sampling.next() {
		response := session.handle(request) as Response
		checksum += response.encode().len
	}
	sampling.report('${name}/cached+encode')
	println('request checksum=${checksum}; iterations=${b.iterations}')
}
