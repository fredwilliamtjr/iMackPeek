import SwiftUI
import AppKit

struct FullDiskAccessHelpView: View {
    @ObservedObject var model: BookmarksSyncViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Permita acesso aos favoritos").font(.title2.bold())
                    Text("O iMackPeek precisa de Acesso Total ao Disco para ler e sincronizar os favoritos protegidos dos seus navegadores.")
                        .foregroundStyle(.secondary)
                }
            }
            Text("A liberação é feita por você nos Ajustes do macOS. O aplicativo não consegue ativar essa permissão sozinho.")
                .font(.callout)
            VStack(alignment: .leading, spacing: 10) {
                Text("1. Clique em Abrir Ajustes para ir a Acesso Total ao Disco.")
                Text("2. Ative o iMackPeek. Se ele não aparecer, clique em + e selecione iMackPeek na pasta Aplicativos.")
                Text("3. Se o macOS pedir, encerre e reabra o iMackPeek. Depois volte e clique em Verificar acesso.")
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            Button("Mostrar iMackPeek no Finder") { model.revealCurrentApplication() }
                .controlSize(.small)
            if let message = model.accessVerificationMessage {
                Label(message, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Agora não") { model.showingAccessHelp = false }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Verificar acesso") { model.verifyAccess() }
                Button("Abrir Ajustes") { model.openFullDiskAccessSettings() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 570)
        .fixedSize(horizontal: false, vertical: true)
    }
}
