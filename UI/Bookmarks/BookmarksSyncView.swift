import SwiftUI

struct BookmarksSyncView: View {
    @ObservedObject var model: BookmarksSyncViewModel
    @State private var showingConnectionHelp = false

    private var selectedProfiles: [BrowserProfile] {
        model.profiles.filter { model.selectedProfileIDs.contains($0.id) }
    }

    private var canPreparePreview: Bool {
        selectedProfiles.count >= 2 && !model.isBusy &&
            selectedProfiles.allSatisfy { $0.discoveryIssue == nil } &&
            (model.initialMode == .merge || selectedProfiles.contains { $0.id == model.sourceProfileID })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if model.needsFullDiskAccess { accessCard }
                profilesSection
                automaticSyncSection
                if let message = model.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                HStack(alignment: .top, spacing: 12) {
                    Text("Cópias locais dos favoritos são guardadas antes de aplicar alterações.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Abrir backups") { model.revealBackups() }
                        .controlSize(.small)
                        .fixedSize()
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollIndicators(.visible)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.hasSession {
                VStack(spacing: 0) {
                    Divider()
                    initialSyncSection
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }
                .background(.bar)
            }
        }
        .sheet(item: Binding(
            get: { model.preview },
            set: { if $0 == nil { model.cancelPreview() } }
        )) { preview in
            BookmarkInitialPreviewView(model: model, preview: preview)
        }
        .sheet(isPresented: $showingConnectionHelp) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Conectar Chrome e Canary").font(.title2.bold())
                Text("Para receber alterações enquanto estão abertos e respeitar a sincronização da conta Google, estes navegadores usam a conexão local do iMackPeek.")
                Text("1. Abra a página Extensões do navegador.\n2. Ative o Modo do desenvolvedor e escolha Carregar sem compactação.\n3. Selecione a pasta Chromium que o botão abaixo revela.\n4. No ícone da conexão, confirme o perfil se houver mais de um.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Mostrar pasta da conexão") { model.revealConnectionFiles() }
                    Spacer()
                    Button("Concluído") { showingConnectionHelp = false }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 570)
        }
        .sheet(isPresented: $model.showingAccessHelp) {
            FullDiskAccessHelpView(model: model)
        }
        .task { model.presentAccessHelpIfNeeded() }
        .onChange(of: model.needsAccessForSelection) { _ in
            if !showingConnectionHelp { model.presentAccessHelpIfNeeded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshProfiles()
            if !showingConnectionHelp { model.presentAccessHelpIfNeeded() }
        }
    }

    private var accessCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.shield").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 5) {
                Text("Permissão necessária para acessar os favoritos").font(.headline)
                Text("O macOS protege os dados dos navegadores. Libere o iMackPeek em Acesso Total ao Disco para continuar.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Autorizar acesso…") { model.showAccessHelp() }
                .buttonStyle(.borderedProminent)
                .fixedSize()
        }
        .padding(14)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Sincronizar favoritos").font(.title2.bold())
                Spacer()
                Label("Neste Mac", systemImage: "desktopcomputer")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text("Mantenha os favoritos dos seus navegadores em dia. A barra e os demais favoritos aparecem diretamente nas pastas principais de cada navegador.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var profilesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Navegadores e perfis").font(.headline)
                Spacer()
                Button {
                    model.refreshProfiles()
                } label: {
                    Label("Atualizar", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(model.isBusy)
                .help("Procurar navegadores e perfis neste Mac")
            }

            if model.profiles.isEmpty {
                Text("Nenhum perfil encontrado. Abra o Safari, Google Chrome, Chrome Canary ou Firefox para criar um perfil e atualize esta lista.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        Color.clear.frame(width: 20, height: 1)
                        Text("Navegador")
                        Text("Perfil")
                        Text("Status")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    ForEach(model.profiles) { profile in
                        GridRow(alignment: .top) {
                            Toggle(profile.displayName, isOn: Binding(
                                get: { model.selectedProfileIDs.contains(profile.id) },
                                set: { model.setSelected(profile.id, selected: $0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .disabled(model.isBusy)
                            .accessibilityLabel("Sincronizar \(profile.displayName)")

                            Text(profile.browser.name)
                                .frame(minWidth: 115, alignment: .leading)
                            Text(profile.name)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                            Text(profileStatus(profile))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 150, maxWidth: 230, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.callout)
                    }
                }
            }

            Text(selectedProfiles.count >= 2
                 ? "\(selectedProfiles.count) perfis selecionados."
                 : "Selecione pelo menos dois perfis para sincronizar.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Safari pode permanecer aberto. Chrome e Canary recebem alterações abertos pela conexão do iMackPeek. Firefox precisa estar fechado para receber alterações; os envios pendentes serão tentados automaticamente.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Conectar Chrome/Canary…") { showingConnectionHelp = true }
                .controlSize(.small)
        }
        .padding(14)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }

    private var initialSyncSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Primeira sincronização").font(.headline)
            Picker("Começar com", selection: $model.initialMode) {
                ForEach(BookmarkInitialMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.isBusy)

            if model.initialMode == .merge {
                Text("Reúne os favoritos dos perfis selecionados para começar com uma coleção em comum.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Usa os favoritos de um perfil como ponto de partida e substitui os favoritos dos demais perfis selecionados.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Perfil de origem", selection: $model.sourceProfileID) {
                    if !selectedProfiles.contains(where: { $0.id == model.sourceProfileID }) {
                        Text("Escolha um perfil…").tag("")
                    }
                    ForEach(selectedProfiles) { profile in
                        Text(profile.displayName).tag(profile.id)
                    }
                }
                .disabled(model.isBusy || selectedProfiles.isEmpty)
            }

            HStack {
                Text("Você poderá revisar as alterações antes de aplicar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Visualizar primeira sincronização") {
                    Task { await model.preparePreview() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canPreparePreview)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }

    private var automaticSyncSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: model.isEnabled ? "arrow.triangle.2.circlepath" : "pause.circle")
                    .foregroundStyle(model.isEnabled ? Color.green : Color.secondary)
                Text("Sincronização automática").font(.headline)
                Text(model.hasSession ? (model.isEnabled ? "Ativada" : "Pausada") : "Não configurada")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if model.isBusy {
                    ProgressView().controlSize(.small)
                }
            }

            Text(model.statusText)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            if !model.lastSyncDescription.isEmpty {
                Text(model.lastSyncDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if model.hasSession {
                HStack(spacing: 10) {
                    Button(model.isEnabled ? "Pausar" : "Retomar sincronização") {
                        model.toggleAutomatic()
                    }
                    .disabled(!model.isEnabled && selectedProfiles.count < 2)
                    Button("Sincronizar agora") {
                        Task { await model.syncNow() }
                    }
                    .disabled(selectedProfiles.count < 2)
                    Button("Reconfigurar…") { model.reconfigure() }
                }
                .disabled(model.isBusy)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }

    private func profileStatus(_ profile: BrowserProfile) -> String {
        if let issue = profile.discoveryIssue { return issue }
        guard model.selectedProfileIDs.contains(profile.id) else { return "Fora da sincronização" }
        return model.profileStatuses[profile.id] ?? "Aguardando primeira sincronização"
    }
}

private struct BookmarkInitialPreviewView: View {
    @ObservedObject var model: BookmarksSyncViewModel
    let preview: BookmarkSyncPreview

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Revisar primeira sincronização").font(.title2.bold())
                Text(preview.summary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if preview.replacesExisting {
                    Label("Os favoritos dos outros perfis serão substituídos pelos favoritos da origem escolhida.", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(preview.changes) { change in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(change.name).font(.headline)
                                Spacer()
                                Text("\(change.beforeCount) → \(change.afterCount) favoritos")
                                    .font(.callout)
                                    .monospacedDigit()
                            }
                            Text(change.details)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                    }
                    Text("Uma cópia local dos favoritos atuais será guardada antes de aplicar. Depois, as alterações serão sincronizadas automaticamente entre os perfis selecionados.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let message = model.errorMessage {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
            }
            Divider()
            HStack {
                if model.isBusy {
                    ProgressView().controlSize(.small)
                    Text("Aplicando favoritos…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancelar") { model.cancelPreview() }
                    .keyboardShortcut(.cancelAction)
                Button("Aplicar e iniciar sincronização", role: preview.replacesExisting ? .destructive : nil) {
                    Task { await model.applyPreview() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .disabled(model.isBusy)
            .padding(20)
        }
        .frame(width: 640, height: 500)
        .interactiveDismissDisabled(model.isBusy)
    }
}
