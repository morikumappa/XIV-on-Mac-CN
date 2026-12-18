//
//  PatchController.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 26.02.22.
//

import Foundation
import OrderedCollections
import SeeURL
import SwiftUI

@MainActor
final class PatchController: ObservableObject {
    @Published private(set) var downloadName = ""
    @Published private(set) var installName = ""
    @Published private(set) var downloadProgress = 0.0
    @Published private(set) var fileProgress = 0.0
    @Published private(set) var installed = 0
    @Published private(set) var count = 0
    @Published private(set) var transfer = ""
    /// 单文件进度条开关：上游串行下载有单文件粒度故显示；CN 后端为并发下载只报全程字节，隐藏避免重复
    @Published var showFileProgress = true
    /// CN：是否已在安装阶段标记过「下载完成」（只标记一次，防止并发应用报告来回改写下载条）
    private var cnSeenApply = false

    func install(_ patches: [Patch]) async throws {
        guard !patches.isEmpty else { return }
        count = patches.count
        installed = 0
        downloadProgress = 0
        fileProgress = 0
        downloadName = ""
        installName = NSLocalizedString(
            "PATCH_INSTALLATION_WAITING", comment: "")
        transfer = ""
        try await backgroundWork {
            try PatchDownloadService.install(
                patches,
                download: { name, overall, file, transfer in
                    DispatchQueue.main.async {
                        self.downloadName = name
                        self.downloadProgress = overall
                        self.fileProgress = file
                        self.transfer = transfer
                    }
                },
                installation: { name, completed in
                    DispatchQueue.main.async {
                        self.installName = name
                        self.installed = completed
                    }
                })
        }
    }
    // MARK: CN（P8）：V3 增量更新进度灌入原版 patching 视图——UI 与上游完全一致，数据源 SdoBridge 轮询

    /// CN：更新开始（packageCount = 增量包数，驱动 Installing 区进度条）
    func cnBegin(packageCount: Int) {
        count = packageCount
        installed = 0
        downloadProgress = 0
        fileProgress = 0
        downloadName = ""
        installName = ""
        transfer = ""
        showFileProgress = false
        cnSeenApply = false
    }

    /// CN：下载进度（file = 当前包名，fraction = 总体进度，transfer = "已下 / 总量 · 速度"）
    func cnSet(file: String, fraction: Double, transfer: String, installName: String) {
        downloadName = file
        downloadProgress = fraction
        fileProgress = fraction
        self.transfer = transfer
        self.installName = installName
    }

    /// CN：全部增量包应用完成
    func cnFinish() {
        installed = count
        installName = ""
    }

    /// CN：应用阶段（IsByteProgress=false，Progress/Total 为差分文件数）→ 驱动 Installing 区。
    /// 下载条仅在首次应用报告时收尾为「下载完成」——此后回退全量下载的字节报告会接管下载条。
    func cnApply(applied: Int, total: Int, file: String) {
        if !cnSeenApply {
            downloadProgress = 1
            transfer = "下载完成"
            cnSeenApply = true
        }
        count = total
        installed = applied
        installName = file
    }
}

#if DEBUG
    extension PatchController {
        static var preview: PatchController {
            let model = PatchController()
            model.downloadName = "D2026.09.01.0000.0000.patch"
            model.installName = "D2026.08.25.0000.0000.patch"
            model.downloadProgress = 0.62
            model.fileProgress = 0.38
            model.installed = 2
            model.count = 5
            model.transfer = "1.6 GB / 4.2 GB · 18 MB/s"
            return model
        }
    }

    #Preview("Patch progress") {
        PatchProgressView(model: .preview).padding(24).frame(width: 304)
            .tint(XOMStyle.accent)
    }
#endif

private enum PatchDownloadService {
    static func install(
        _ patches: [Patch],
        download: @escaping (String, Double, Double, String) -> Void,
        installation: @escaping (String, Int) -> Void
    ) throws {
        let total = Patch.totalLength(patches)
        var completed: Int64 = 0
        try PatchPipeline.run(
            patches,
            download: { patch, _ in
                let previous = completed
                try fetch(patch) { size, now, speed in
                    let transfer = String(
                        localized:
                            "\(ByteCountFormatter.string(fromByteCount: previous + now, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)) · \(ByteCountFormatter.string(fromByteCount: speed, countStyle: .file))/s"
                    )
                    download(
                        patch.name, fraction(previous + now, total),
                        fraction(now, size), transfer)
                }
                completed += patch.length
                download(
                    patch.name, fraction(completed, total), 1,
                    String(
                        localized:
                            "\(ByteCountFormatter.string(fromByteCount: completed, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
                    )
                )
            },
            install: { patch, index in
                installation(patch.name, index)
                try patch.install()
                installation(patch.name, index + 1)
            })
        FFXIVRepo.verToBck()
    }

    static func fraction(_ value: Int64, _ total: Int64) -> Double {
        total > 0 ? min(1, max(0, Double(value) / Double(total))) : 0
    }

    private static func fetch(
        _ patch: Patch, progress: @escaping (Int64, Int64, Int64) -> Void
    )
        throws
    {
        let headers: OrderedDictionary = [
            "User-Agent": Patch.userAgent,
            "Accept-Encoding":
                "*/*,application/metalink4+xml,application/metalink+xml",
            "Host": "patch-dl.ffxiv.com",
            "Connection": "Keep-Alive",
            "Want-Digest": "SHA-512;q=1, SHA-256;q=1, SHA;q=0.1",
        ]
        for attempt in 0...3 {
            do {
                try HTTPClient.fetchFile(
                    url: patch.url,
                    destinationUrl: Patch.dir.appendingPathComponent(
                        patch.path),
                    headers: headers, progressCallback: progress)
                return
            } catch {
                if attempt == 3 { throw error }
            }
        }
    }
}

struct PatchProgressView: View {
    @ObservedObject var model: PatchController
    /// CN 增量更新（P0-2）专用取消入口；国际服补丁不传，不显示按钮
    var cancel: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Downloading", systemImage: "arrow.down.circle").font(
                .headline)
            ProgressView(value: model.downloadProgress)
            Text(model.transfer).font(.caption).monospacedDigit()
                .foregroundStyle(.secondary)
            if model.showFileProgress {
                Text(model.downloadName).font(.caption).lineLimit(1).truncationMode(
                    .middle)
                ProgressView(value: model.fileProgress)
            }
            Divider()
            Label("Installing", systemImage: "shippingbox").font(.headline)
            ProgressView(
                value: Double(model.installed),
                total: Double(max(1, model.count))
            ).tint(XOMStyle.cyan)
            Text("\(model.installed) / \(model.count)").font(.caption)
                .monospacedDigit()
            Text(model.installName).font(.caption).lineLimit(1).truncationMode(
                .middle
            ).foregroundStyle(
                .secondary)
            if let cancel {
                Divider()
                Button("取消更新", role: .cancel, action: cancel)
            }
        }
    }
}
