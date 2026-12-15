import { InlayHintKind, workspace } from 'vscode'
import {
  InlayHintRequest,
  type LanguageClient
} from 'vscode-languageclient/node'

const section = 'v.inlayHints'

export function configureInlayHints(client: LanguageClient) {
  client.middleware.provideInlayHints = async (doc, range, token, next) => {
    const settings = workspace.getConfiguration(section, doc.uri)
    const types = settings.get<boolean>('variableTypes')
    const names = settings.get<boolean>('parameterNames')
    if (!types && !names) return

    const result = next(doc, range, token)
    if (types && names) return result

    const hidden = types ? InlayHintKind.Parameter : InlayHintKind.Type
    return (await result)?.filter(hint => hint.kind !== hidden)
  }

  const feature = client.getFeature(InlayHintRequest.method)
  return workspace.onDidChangeConfiguration(event => {
    if (!event.affectsConfiguration(section)) return
    for (const document of workspace.textDocuments) {
      const provider = feature.getProvider(document)
      if (!provider) continue
      provider.onDidChangeInlayHints.fire()
      break
    }
  })
}
