import SwiftUI
import AuthenticationServices
import PolarFlowCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    @AppStorage(SyncSettings.includeContinuousKey) private var includeContinuous = true
    @AppStorage(SyncSettings.includeExercisesKey) private var includeExercises = true
    @AppStorage(SyncSettings.initialLookbackKey) private var initialLookbackDays = 7
    @AppStorage(SyncSettings.backgroundEnabledKey) private var backgroundEnabled = true
    @AppStorage(SyncSettings.includeRRKey) private var includeRR = true
    @AppStorage(SyncSettings.includeExerciseSDNNKey) private var includeExerciseSDNN = true
    @AppStorage(SyncSettings.includeNightlyRMSSDKey) private var includeNightlyRMSSD = false

    @State private var confirmDisconnect = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                if !model.isConfigured {
                    Section {
                        Label("Brak konfiguracji klienta Polar AccessLink. Uzupełnij Config/Secrets.xcconfig i zbuduj aplikację ponownie.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                statusSection
                syncSection
                settingsSection
                hrvSection
                dangerSection
            }
            .navigationTitle("Polar → Zdrowie")
            .disabled(model.isBusy)
            .overlay {
                if model.isBusy { ProgressView().controlSize(.large) }
            }
            .alert("Błąd", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .refreshable {
                if model.isConnected && model.healthCanWrite { await model.syncNow() }
            }
        }
    }

    // MARK: Sections

    private var statusSection: some View {
        Section("Połączenia") {
            HStack {
                Label("Polar Flow", systemImage: "applewatch.radiowaves.left.and.right")
                Spacer()
                if model.isConnected {
                    Text(model.polarUserID.map { "ID \($0)" } ?? "Połączono")
                        .foregroundStyle(.green)
                } else {
                    Button("Połącz") { Task { await connectPolar() } }
                        .disabled(!model.isConfigured)
                }
            }
            HStack {
                Label("Zdrowie", systemImage: "heart.fill")
                    .foregroundStyle(.primary, .red)
                Spacer()
                if model.healthNeedsPrompt || !model.healthCanWrite {
                    Button("Zezwól") { Task { await model.requestHealthAccess() } }
                } else if model.deniedKinds.isEmpty {
                    Text("Zapis dozwolony").foregroundStyle(.green)
                } else {
                    Text("Częściowo").foregroundStyle(.orange)
                }
            }
            if !model.healthNeedsPrompt && model.healthCanWrite && !model.deniedKinds.isEmpty {
                Text("Brak zgody na: \(model.deniedKinds.map(\.displayName).joined(separator: ", ")). Te dane zostaną pominięte. Zmień to w Ustawieniach › Zdrowie › Dostęp do danych i urządzenia.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var syncSection: some View {
        Section {
            Button {
                Task { await model.syncNow() }
            } label: {
                Label("Synchronizuj teraz", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(!model.isConnected || !model.healthCanWrite)

            if let lastSync = model.lastSync {
                LabeledContent("Ostatnia synchronizacja") {
                    Text(lastSync, format: .relative(presentation: .named))
                }
            }
            if let report = model.lastReport {
                Text(report.summary).font(.callout)
                ForEach(report.warnings, id: \.self) { warning in
                    Text(warning).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Synchronizacja")
        } footer: {
            Text("Tętno całodobowe (próbki co ok. 5 min), tętno i odstępy RR z treningów przesłanych do Polar Flow w ciągu ostatnich 30 dni oraz HRV. Ponowna synchronizacja nie tworzy duplikatów.")
        }
    }

    private var settingsSection: some View {
        Section("Ustawienia") {
            Toggle("Tętno całodobowe (24/7)", isOn: $includeContinuous)
            Toggle("Tętno z treningów", isOn: $includeExercises)
            Stepper("Pierwsza synchronizacja: \(initialLookbackDays) dni wstecz",
                    value: $initialLookbackDays, in: 1...28)
            Toggle("Synchronizacja w tle", isOn: $backgroundEnabled)
                .onChange(of: backgroundEnabled) { _, _ in SyncCoordinator.scheduleBackgroundRefresh() }
        }
    }

    private var hrvSection: some View {
        Section {
            Toggle("Odstępy RR z treningów", isOn: $includeRR)
            Toggle("HRV (SDNN) liczone z RR treningów", isOn: $includeExerciseSDNN)
            Toggle("Nocne HRV (RMSSD) z Nightly Recharge", isOn: $includeNightlyRMSSD)
        } header: {
            Text("HRV i RR")
        } footer: {
            Text("""
            RR wymaga treningu z czujnikiem rejestrującym odstępy RR (np. Polar H10) i zapisywany jest jako seria uderzeń serca.             SDNN liczone jest w 5-minutowych oknach po odfiltrowaniu artefaktów (zakres 250–2000 ms, zmiana ≤ 20%);             podczas wysiłku jest znacznie niższe niż w spoczynku.             Zdrowie ma tylko typ HRV SDNN – nocne RMSSD z Polar zostanie zapisane w tym typie z oznaczeniem miary w metadanych,             więc nie jest bezpośrednio porównywalne z pomiarami Apple Watch.
            """)
        }
    }

    private var dangerSection: some View {
        Section {
            if model.isConnected {
                Button("Odłącz konto Polar", role: .destructive) { confirmDisconnect = true }
                    .confirmationDialog("Odłączyć konto Polar?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                        Button("Odłącz", role: .destructive) { Task { await model.disconnect() } }
                    } message: {
                        Text("Dane już zapisane w aplikacji Zdrowie pozostaną.")
                    }
            }
            Button("Usuń zaimportowane dane ze Zdrowia", role: .destructive) { confirmDelete = true }
                .disabled(!model.healthCanWrite)
                .confirmationDialog("Usunąć wszystkie dane tętna, RR i HRV zapisane przez tę aplikację?",
                                    isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Usuń", role: .destructive) { Task { await model.deleteImportedData() } }
                }
        }
    }

    // MARK: Actions

    private func connectPolar() async {
        let url = model.makeAuthorizationURL()
        do {
            let callback = try await webAuthenticationSession.authenticate(
                using: url,
                callback: .customScheme(AppConfig.callbackScheme),
                preferredBrowserSession: .shared,
                additionalHeaderFields: [:]
            )
            await model.completeAuthorization(callback: callback)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // anulowane przez użytkownika
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}
