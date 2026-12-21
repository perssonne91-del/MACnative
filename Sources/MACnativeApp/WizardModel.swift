import AppKit
import Foundation
import SwiftUI
import MACnativeCore

/// État global de l'assistant MACnative (4 étapes).
@MainActor
final class WizardModel: ObservableObject {

    enum Phase: Int, CaseIterable, Identifiable {
        case source
        case machine
        case translation
        case output

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .source: return "Installateur"
            case .machine: return "Machine"
            case .translation: return "Traduction"
            case .output: return "Export"
            }
        }
    }

    @Published var phase: Phase = .source

    // Étape 1 : source
    @Published var installerPath: String = ""
    @Published var installer: InstallerSource?
    @Published var sourceError: String?

    // Étape 2 : machine
    @Published var machine: MachineProfile?
    @Published var machineError: String?

    // Étape 3 : traduction
    @Published var isTranslating = false
    @Published var progressMessage = ""
    @Published var progressFraction: Double = 0
    @Published var completedSteps: [PatchEngine.Step] = []
    @Published var currentStep: PatchEngine.Step?
    @Published var report: PatchEngine.Report?
    @Published var workDirectory: URL?

    // Étape 4 : export
    @Published var outputFormat: OutputBuilder.OutputFormat = .diskImage
    @Published var usbTargets: [USBTarget] = []
    @Published var selectedUSB: USBTarget?
    @Published var confirmedErase = false
    @Published var isExporting = false
    @Published var exportMessage = ""
    @Published var exportFraction: Double = 0
    @Published var exportResult: OutputBuilder.Result?
    @Published var exportError: String?

    var canGoToMachine: Bool { installer != nil }
    var canGoToTranslation: Bool { machine != nil && installer != nil }

    // MARK: - Étape 1

    func browseInstaller() {
        let panel = NSOpenPanel()
        panel.title = "Choisir l'installateur macOS"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedFileTypes = ["app", "dmg", "iso", "pkg"]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        installerPath = url.path
        inspectInstaller()
    }

    func inspectInstaller() {
        sourceError = nil
        installer = nil
        guard !installerPath.isEmpty else { return }
        do {
            let source = try InstallerSource.inspect(at: installerPath)
            installer = source
            Log.info("Installateur analysé : \(source.version.fullDisplayName) (\(source.kind.description))")
        } catch {
            sourceError = error.localizedDescription
        }
    }

    // MARK: - Étape 2

    func detectMachine() {
        machineError = nil
        machine = nil
        do {
            let profile = try MachineProfile.detect()
            machine = profile
        } catch {
            machineError = error.localizedDescription
        }
    }

    func refreshUSBTargets() {
        usbTargets = USBTarget.listRemovableDisks()
        if let selected = selectedUSB, !usbTargets.contains(where: { $0.id == selected.id }) {
            selectedUSB = nil
            confirmedErase = false
        }
    }

    // MARK: - Étape 3 : traduction

    func beginTranslation() {
        guard let installer = installer, let machine = machine else { return }

        let workURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MACnative-\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        workDirectory = workURL

        isTranslating = true
        completedSteps = []
        progressFraction = 0
        progressMessage = "Démarrage…"
        report = nil

        Task.detached(priority: .userInitiated) { [weak self] in
            let engine = PatchEngine(installer: installer, machine: machine, workDirectory: workURL)
            do {
                let result = try engine.translate { progress in
                    Task { @MainActor [weak self] in
                        self?.progressMessage = progress.message
                        self?.progressFraction = progress.fraction
                        self?.currentStep = progress.step
                        if let current = self?.currentStep, !(self?.completedSteps ?? []).contains(current) {
                            self?.completedSteps.append(current)
                        }
                    }
                }
                await MainActor.run { [weak self] in
                    self?.report = result
                    self?.isTranslating = false
                    self?.phase = .output
                    self?.refreshUSBTargets()
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.isTranslating = false
                    self?.sourceError = error.localizedDescription
                    Log.error("Traduction échouée : \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Étape 4 : export

    func produceOutput() {
        guard let installer = installer,
              let machine = machine,
              let report = report,
              let workDirectory = workDirectory
        else { return }

        exportError = nil
        exportResult = nil
        isExporting = true
        exportFraction = 0
        exportMessage = "Démarrage de l'export…"

        let format = outputFormat
        let usbDisk = outputFormat == .bootableUSB ? selectedUSB?.id : nil

        Task.detached(priority: .userInitiated) { [weak self] in
            let builder = OutputBuilder(workDirectory: workDirectory)
            do {
                let result = try builder.produce(
                    format: format,
                    translatedAppURL: report.translatedAppURL,
                    installer: installer,
                    machine: machine,
                    usbDisk: usbDisk
                ) { message, fraction in
                    Task { @MainActor [weak self] in
                        self?.exportMessage = message
                        self?.exportFraction = fraction
                    }
                }
                await MainActor.run { [weak self] in
                    self?.exportResult = result
                    self?.isExporting = false
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.exportError = error.localizedDescription
                    self?.isExporting = false
                    Log.error("Export échoué : \(error.localizedDescription)")
                }
            }
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
