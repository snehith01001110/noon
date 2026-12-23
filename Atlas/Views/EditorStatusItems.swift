import AtlasCore
import SwiftUI

// ED3: the status bar's right end while a file is open, as VS Code's: line and column,
// indentation, encoding, line endings, language. The caret moves on every key, so only
// these labels observe it.

struct EditorStatusItems: View {
    @ObservedObject var workbench: WorkbenchModel
    var body: some View {
        if let key = workbench.activeFile {
            EditorStatusLabels(status: workbench.document(key).status)
        }
    }
}

struct EditorStatusLabels: View {
    @ObservedObject var status: EditorStatus
    var body: some View {
        if let info = status.info {
            HStack(spacing: AtlasTheme.Space.xl) {
                Text(info.position).monospacedDigit().accessibilityLabel("Line \(info.line), column \(info.column)")
                // A narrow window keeps the position and the language.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AtlasTheme.Space.xl) {
                        Text(info.indentation.title)
                        Text(info.encoding)
                        Text(info.lineEnding)
                        Text(info.language.title)
                    }
                    Text(info.language.title)
                }
            }
            .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
            .padding(.horizontal, AtlasTheme.Space.m)
        }
    }
}
