import type { LanguageClient } from 'vscode-languageclient/node'

export class Server {
  private client?: LanguageClient
  private pending = Promise.resolve()
  private generation: number | undefined = 0

  constructor(private readonly create: () => LanguageClient) {}

  restart(): Promise<void> {
    if (this.generation === undefined) return this.pending
    const generation = ++this.generation
    const next = this.pending.then(() => this.replace(generation))
    this.pending = next.catch(() => {})
    return next
  }

  private async replace(generation: number) {
    if (this.generation !== generation) return
    await this.client?.dispose()
    this.client = undefined
    if (this.generation !== generation) return

    const client = this.create()
    try {
      await client.start()
      this.client = client
    } catch (error) {
      await client.dispose().catch(() => {})
      throw error
    }
  }

  async dispose() {
    this.generation = undefined
    await this.pending
    await this.client?.dispose()
    this.client = undefined
  }
}
