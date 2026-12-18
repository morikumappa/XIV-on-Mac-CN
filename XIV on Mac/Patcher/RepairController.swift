//
//  RepairController.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 27.05.22.
//

import Foundation
import SwiftUI
import XIVLauncher

private struct RepairProgress: Decodable {
    let currentStep, currentFile: String
    let total, progress, speed: Int64
    enum CodingKeys: String, CodingKey {
        case currentStep = "CurrentStep"
        case currentFile = "CurrentFile"
        case total = "Total"
        case progress = "Progress"
        case speed = "Speed"
    }

    static func read() -> RepairProgress? {
        guard let pointer = queryRepairProgress() else { return nil }
        defer { free(UnsafeMutableRawPointer(mutating: pointer)) }
        return try? JSONDecoder().decode(
            Self.self, from: Data(String(cString: pointer).utf8))
    }
}

#if DEBUG
    extension RepairController {
        static var preview: RepairController {
            let model = RepairController()
            model.status = String(localized: "Checking game files…")
            model.file = "game/sqpack/ffxiv/000000.win32.dat0"
            model.progress = 0.45
            model.slots = [
                RepairSlot(id: 0, name: "sqpack/ffxiv/000000.win32.dat0", fraction: 0.41),
                RepairSlot(id: 1, name: "sqpack/ffxiv/000001.win32.dat0", fraction: 0.87),
                RepairSlot(id: 2, name: "sqpack/ex1/ex1.f1b0b0.pc", fraction: 0.12),
                RepairSlot(id: 3, name: "sqpack/ex4/ex4.f1b0b0.pc", fraction: 1.0),
            ]
            return model
        }
    }

    #Preview("Repair progress") {
        RepairProgressView(model: .preview).padding(24).frame(width: 304)
            .tint(XOMStyle.accent)
    }
#endif

/// 并行校验槽位（每槽一个文件 + 单文件进度）：给 RepairProgressView 画细进度条用
struct RepairSlot: Identifiable {
    let id: Int
    let name: String
    let fraction: Double
}

@MainActor
final class RepairController: ObservableObject {
    @Published private(set) var status = ""
    @Published private(set) var file = ""
    @Published private(set) var slots: [RepairSlot] = []
    @Published private(set) var progress = 0.0

    // MARK: CN（P8）：修复进度灌入原版 repairing 视图——UI 与上游完全一致，数据源 SdoBridge.repairProgress
    func cnSet(status: String, file: String, progress: Double, slots: [RepairSlot] = []) {
        self.status = status
        self.file = file
        self.progress = progress
        self.slots = slots
    }

    func repair(_ result: LoginResult) async -> String {
        status = String(localized: "Checking game files…")
        file = ""
        progress = 0
        let polling = Task {
            while !Task.isCancelled {
                if let update = try? await backgroundWork({
                    RepairProgress.read()
                }) {
                    guard !Task.isCancelled else { break }
                    let step = NSLocalizedString(
                        update.currentStep, comment: "")
                    status = String(
                        localized:
                            "\(step) · \(ByteCountFormatter.string(fromByteCount: update.speed, countStyle: .file))/s"
                    )
                    file = update.currentFile
                    progress =
                        update.total > 0
                        ? min(
                            1,
                            max(
                                0,
                                Double(update.progress) / Double(update.total)))
                        : 0
                }
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch {
                    break
                }
            }
        }
        let resultMessage =
            (try? await backgroundWork {
                Wine.kill()
                return result.repairGame()
            }) ?? String(localized: "Repair could not be completed.")
        polling.cancel()
        await polling.value
        return localizedRepairResult(resultMessage)
    }

    private func localizedRepairResult(_ message: String) -> String {
        let scanner = Scanner(string: message)
        if scanner.scanString("XIV on Mac has successfully repaired") != nil,
            let count = scanner.scanInt(),
            let suffix = scanner.scanUpToCharacters(from: .newlines),
            ["game file.", "game files."].contains(suffix), scanner.isAtEnd
        {
            return String(localized: "Game files repaired: \(count)")
        }
        return NSLocalizedString(message, comment: "")
    }
}

/// 3pt 细进度条：比主进度条窄，槽位级单文件进度用
struct ThinProgress: View {
    var fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                // 系统默认控件强调色（跟随系统设置的蓝色），不用 app 强调色（红）太扎眼
                Capsule().fill(Color(nsColor: .controlAccentColor))
                    .frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: 3)
        .animation(.linear(duration: 0.25), value: fraction)
    }
}

struct RepairProgressView: View {
    @ObservedObject var model: RepairController
    /// P2-9：菜单「修复游戏文件」取消入口
    var cancel: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ProgressView(value: model.progress)
            Text(model.status).font(.callout)
            if !model.file.isEmpty {
                Text(model.file).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(
                        .middle)
            }
            // 并行校验：每个并发槽一行「文件名 + 3pt 细进度条」
            ForEach(model.slots) { slot in
                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.name).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    ThinProgress(fraction: slot.fraction)
                }
            }
            if let cancel {
                Button("取消修复", role: .cancel, action: cancel)
            }
        }
    }
}
