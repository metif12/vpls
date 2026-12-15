import { Disposable, type LogOutputChannel, workspace } from 'vscode'
import {
  type InitializeParams,
  LanguageClient,
  SemanticTokenTypes
} from 'vscode-languageclient/node'
import { lensCommands, type Runnable, registerCodeLenses } from './codeLens'
import { configureInlayHints } from './inlayHints'

const lexical = new Set<string>([
  SemanticTokenTypes.keyword,
  SemanticTokenTypes.comment,
  SemanticTokenTypes.string,
  SemanticTokenTypes.number
])

export class Client extends LanguageClient {
  private readonly bindings: Disposable

  constructor(
    outputChannel: LogOutputChannel,
    debug: (target: Runnable) => Promise<void>
  ) {
    const settings = workspace.getConfiguration('v')
    const command = settings.get<string>('server.path')?.trim()
    if (!command) throw new Error('Set v.server.path to the server executable')
    const compiler = settings.get<string>('compiler.path')?.trim()
    const env = compiler ? { ...process.env, VPLS_VEXE: compiler } : process.env
    const server = { command, options: { env } }
    const codeLens = settings.get('codeLens')
    const options = {
      documentSelector: [
        { language: 'v', scheme: 'file' },
        { language: 'v', scheme: 'untitled' }
      ],
      initializationOptions: { ...lensCommands, codeLens },
      outputChannel
    }
    super('v', 'V', server, options)
    this.bindings = Disposable.from(
      configureInlayHints(this),
      registerCodeLenses(this, env.VPLS_VEXE ?? 'v', debug)
    )
  }

  override dispose(timeout?: number) {
    this.bindings.dispose()
    return super.dispose(timeout)
  }

  protected override fillInitializeParams(params: InitializeParams): void {
    super.fillInitializeParams(params)
    const tokens = params.capabilities.textDocument?.semanticTokens
    if (!tokens) return

    tokens.tokenModifiers.push('mutable', 'global')
    tokens.tokenTypes = tokens.tokenTypes.filter(type => !lexical.has(type))
  }
}
