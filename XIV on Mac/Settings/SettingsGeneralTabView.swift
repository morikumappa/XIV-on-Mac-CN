//
//  SettingsGeneralTabView.swift
//  XIV on Mac
//
//  Created by Chris Backas on 1/14/23.
//

import SeeURL
import SwiftUI

struct SettingsGeneralTabView: View {
    @StateObject private var viewModel = ViewModel()
    var body: some View {
        VStack(spacing: 18) {
            SettingsSection(
                title: "SETTINGS_GENERAL_TITLE_NETWORK", symbol: "network"
            ) {
                HStack {
                    Toggle(
                        "SETTINGS_DOWNLOAD_LIMIT",
                        isOn: $viewModel.limitDownloadEnabled)
                    Spacer()
                    TextField(
                        "SETTINGS_DOWNLOAD_LIMIT_PLACEHOLDER",
                        text: $viewModel.limitDownloadSpeed
                    )
                    .frame(width: 75).disabled(!viewModel.limitDownloadEnabled)
                    Text("SETTINGS_DOWNLOAD_LIMIT_UNITS").foregroundStyle(
                        .secondary)
                }
            }
            SettingsSection(
                title: "SETTINGS_GENERAL_TITLE_INPUT", symbol: "keyboard"
            ) {
                HStack {
                    Picker(
                        "SETTINGS_GENERAL_INPUT_LEFT_OPTION",
                        selection: $viewModel.leftOptionIsAlt
                    ) {
                        Text("SETTINGS_GENERAL_INPUT_BUTTON_WINDOWS_ALT").tag(
                            true)
                        Text("SETTINGS_GENERAL_INPUT_BUTTON_MACOS_OPTION").tag(
                            false)
                    }
                    Picker(
                        "SETTINGS_GENERAL_INPUT_RIGHT_OPTION",
                        selection: $viewModel.rightOptionIsAlt
                    ) {
                        Text("SETTINGS_GENERAL_INPUT_BUTTON_WINDOWS_ALT").tag(
                            true)
                        Text("SETTINGS_GENERAL_INPUT_BUTTON_MACOS_OPTION").tag(
                            false)
                    }
                }
                HStack {
                    Picker(
                        "SETTINGS_GENERAL_INPUT_LEFT_COMMAND",
                        selection: $viewModel.leftCommandIsCtrl
                    ) {
                        Text("SETTINGS_GENERAL_INPUT_BUTTON_CTRL").tag(true)
                        Text("SETTINGS_GENERAL_INPUT_BUTTON_ALT").tag(false)
                    }
                    Picker(
                        "SETTINGS_GENERAL_INPUT_RIGHT_COMMAND",
                        selection: $viewModel.rightCommandIsCtrl
                    ) {
                        Text("SETTINGS_GENERAL_INPUT_BUTTON_CTRL").tag(true)
                        Text("SETTINGS_GENERAL_INPUT_BUTTON_ALT").tag(false)
                    }
                }
            }
        }.textFieldStyle(.roundedBorder)
    }
}

#if DEBUG
    #Preview("General") {
        ScrollView {
            SettingsGeneralTabView().padding(28)
        }
        .frame(width: 755, height: 640)
        .tint(XOMStyle.accent)
    }
#endif

extension SettingsGeneralTabView {
    @MainActor class ViewModel: ObservableObject {
        @Published var limitDownloadEnabled: Bool = HTTPClient.maxSpeed > 0 {
            didSet { updateHTTPMaxSpeed() }
        }

        @Published var limitDownloadSpeed: String = .init(HTTPClient.maxSpeed) {
            didSet { updateHTTPMaxSpeed() }
        }

        @Published var leftOptionIsAlt: Bool = Wine.leftOptionIsAlt {
            didSet { Wine.leftOptionIsAlt = leftOptionIsAlt }
        }

        @Published var rightOptionIsAlt: Bool = Wine.rightOptionIsAlt {
            didSet { Wine.rightOptionIsAlt = rightOptionIsAlt }
        }

        @Published var leftCommandIsCtrl: Bool = Wine.leftCommandIsCtrl {
            didSet { Wine.leftCommandIsCtrl = leftCommandIsCtrl }
        }

        @Published var rightCommandIsCtrl: Bool = Wine.rightCommandIsCtrl {
            didSet { Wine.rightCommandIsCtrl = rightCommandIsCtrl }
        }

        private func updateHTTPMaxSpeed() {
            HTTPClient.maxSpeed =
                limitDownloadEnabled ? Double(limitDownloadSpeed) ?? 0.0 : 0.0
        }
    }
}
