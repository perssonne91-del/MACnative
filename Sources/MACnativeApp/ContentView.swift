import AppKit
import SwiftUI
import MACnativeCore

struct ContentView: View {
    @StateObject private var model = WizardModel()

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(phase: model.phase)

            Divider()

            Group {
                switch model.phase {
                case .source: SourceStep(model: model)
                case .machine: MachineStep(model: model)
                case .translation: TranslationStep(model: model)
                case .output: OutputStep(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - En-tête

private struct StepHeader: View {
    let phase: WizardModel.Phase

    var body: some View {
        HStack(spacing: 18) {
            ForEach(WizardModel.Phase.allCases) { step in
                HStack(spacing: 8) {
                    Circle()
                        .fill(step.rawValue <= phase.rawValue ? Color.accentColor : Color.secondary.opacity(0.35))
                        .frame(width: 11, height: 11)
                    Text(step.title)
                        .font(.system(size: 13, weight: step == phase ? .semibold : .regular))
                        .foregroundColor(step == phase ? .primary : .secondary)
                }
                if step != WizardModel.Phase.allCases.last {
                    Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 34, height: 1.5)
                }
            }
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Étape 1 : installateur

private struct SourceStep: View {
    @ObservedObject var model: WizardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TitleBlock(
                title: "Choisissez l'installateur macOS à traduire",
                subtitle: "L'application « Install macOS … » téléchargée depuis l'App Store, une image .dmg/.iso ou un InstallAssistant.pkg. L'original n'est jamais modifié."
            )

            HStack {
                TextField("Chemin de l'installateur", text: $model.installerPath)
                    .textFieldStyle(.roundedBorder)
                Button("Parcourir…") { model.browseInstaller() }
                Button("Analyser") { model.inspectInstaller() }
                    .disabled(model.installerPath.isEmpty)
            }

            if let installer = model.installer {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(installer.version.fullDisplayName, systemImage: "checkmark.seal.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundColor(.green)
                        Text("Type : \(installer.kind.description)")
                        Text("Build : \(installer.build)")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                Spacer()

                HStack {
                    Spacer()
                    Button("Continuer vers la machine") {
                        model.phase = .machine
                        model.detectMachine()
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if let error = model.sourceError {
                ErrorBox(message: error)
                Spacer()
            } else {
                Spacer()
            }
        }
    }
}

// MARK: - Étape 2 : machine

private struct MachineStep: View {
    @ObservedObject var model: WizardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TitleBlock(
                title: "Votre machine",
                subtitle: "MACnative identifie le modèle, le board-id et l'architecture pour adapter l'installateur exactement à ce Mac."
            )

            if let machine = model.machine {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(machine.marketingName, systemImage: "laptopcomputer.and.iphone")
                            .font(.title3.weight(.semibold))
                        ForEach(machine.summary.split(separator: "\n").dropFirst(), id: \.self) { line in
                            Text(String(line)).font(.system(.body, design: .monospaced))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                if let installer = model.installer {
                    let compatible = installer.version.isModernEra || machine.isLegacyIntel
                    if compatible {
                        Label(
                            "Cet installateur (\(installer.version.marketingName)) sera adapté à l'architecture \(machine.architecture).",
                            systemImage: "cpu"
                        )
                        .foregroundColor(.secondary)
                    }
                }

                Spacer()

                HStack {
                    Button("Retour") { model.phase = .source }
                    Spacer()
                    Button("Lancer la traduction") {
                        model.phase = .translation
                        model.beginTranslation()
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if let error = model.machineError {
                ErrorBox(message: error)
                Spacer()
            } else {
                ProgressView("Analyse de la machine…")
                Spacer()
            }
        }
        .onAppear { model.detectMachine() }
    }
}

// MARK: - Étape 3 : traduction

private struct TranslationStep: View {
    @ObservedObject var model: WizardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TitleBlock(
                title: "Traduction de l'installateur",
                subtitle: "MACnative adapte l'installateur à votre machine : board-id, modèle, architecture x86_64/i386 et vérifications de RAM."
            )

            ProgressView(value: model.progressFraction)
                .progressViewStyle(.linear)

            Text(model.progressMessage)
                .foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(PatchEngine.Step.allCases) { step in
                    HStack(spacing: 10) {
                        Image(systemName: icon(for: step))
                            .foregroundColor(color(for: step))
                        Text(step.displayName)
                            .font(.body)
                    }
                }
            }
            .padding(.top, 6)

            if let report = model.report {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Traduction terminée", systemImage: "checkmark.circle.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundColor(.green)
                        ForEach(report.changes, id: \.self) { change in
                            Text("• \(change)")
                                .font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
                Spacer()
                HStack {
                    Button("Ouvrir le rapport") {
                        if let workDirectory = model.workDirectory {
                            model.revealInFinder(workDirectory.appendingPathComponent("RAPPORT-MACnative.txt"))
                        }
                    }
                    Spacer()
                    Button("Continuer vers l'export") { model.phase = .output }
                        .buttonStyle(.borderedProminent)
                }
            } else if model.isTranslating {
                Spacer()
            } else if let error = model.sourceError {
                ErrorBox(message: error)
                Spacer()
            } else {
                Spacer()
            }
        }
    }

    private func icon(for step: PatchEngine.Step) -> String {
        if model.completedSteps.contains(step) { return "checkmark.circle.fill" }
        if model.currentStep == step { return "gearshape.fill" }
        return "circle"
    }

    private func color(for step: PatchEngine.Step) -> Color {
        if model.completedSteps.contains(step) { return .green }
        if model.currentStep == step { return .accentColor }
        return .secondary.opacity(0.5)
    }
}

// MARK: - Étape 4 : export

private struct OutputStep: View {
    @ObservedObject var model: WizardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TitleBlock(
                title: "Export de l'installateur propre",
                subtitle: "Choisissez la forme finale de l'installateur traduit. L'image .dmg/.iso peut être copiée ou gravée ; la clé USB est prête à démarrer."
            )

            Picker("Format :", selection: $model.outputFormat) {
                ForEach(OutputBuilder.OutputFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .pickerStyle(.radio)

            if model.outputFormat == .bootableUSB {
                USBPickerSection(model: model)
            }

            Button("Créer l'installateur adapté") {
                model.produceOutput()
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                model.isExporting ||
                (model.outputFormat == .bootableUSB && (model.selectedUSB == nil || !model.confirmedErase))
            )

            if model.isExporting {
                ProgressView(value: model.exportFraction)
                Text(model.exportMessage).foregroundColor(.secondary)
            }

            if let result = model.exportResult {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Installateur adapté créé", systemImage: "externaldrive.badge.checkmark")
                            .font(.title3.weight(.semibold))
                            .foregroundColor(.green)
                        Text(result.url.path)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                        Button("Afficher dans le Finder") {
                            model.revealInFinder(result.url)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }

            if let error = model.exportError {
                ErrorBox(message: error)
            }

            Spacer()
        }
        .onAppear { model.refreshUSBTargets() }
    }
}

private struct USBPickerSection: View {
    @ObservedObject var model: WizardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Clé USB de destination :").font(.callout.weight(.semibold))
                Button("Actualiser") { model.refreshUSBTargets() }
            }

            if model.usbTargets.isEmpty {
                Text("Aucun disque externe détecté. Branchez une clé USB d'au moins 16 Go puis actualisez.")
                    .foregroundColor(.secondary)
            } else {
                ForEach(model.usbTargets) { target in
                    HStack {
                        Button {
                            model.selectedUSB = target
                            model.confirmedErase = false
                        } label: {
                            HStack {
                                Image(systemName: model.selectedUSB?.id == target.id ? "largecircle.fill.circle" : "circle")
                                VStack(alignment: .leading) {
                                    Text("\(target.name) (\(target.id))")
                                    Text(target.sizeDescription).font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(model.selectedUSB?.id == target.id ? Color.accentColor.opacity(0.12) : Color.clear)
                    )
                }

                if model.selectedUSB != nil {
                    Toggle(
                        "Je confirme l'effacement complet de \(model.selectedUSB?.name ?? "ce disque")",
                        isOn: $model.confirmedErase
                    )
                    .toggleStyle(.checkbox)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

// MARK: - Briques communes

private struct TitleBlock: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.weight(.bold))
            Text(subtitle).font(.callout).foregroundColor(.secondary)
        }
    }
}

private struct ErrorBox: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundColor(.orange)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }
}
