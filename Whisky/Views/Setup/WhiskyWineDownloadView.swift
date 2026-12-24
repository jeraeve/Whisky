//
//  WhiskyWineDownloadView.swift
//  Whisky
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import SwiftUI
import WhiskyKit

struct WhiskyWineDownloadView: View {
    @State private var fractionProgress: Double = 0
    @State private var completedBytes: Int64 = 0
    @State private var totalBytes: Int64 = 0
    @State private var downloadSpeed: Double = 0
    @State private var downloadTask: URLSessionDownloadTask?
    @State private var observation: NSKeyValueObservation?
    @State private var startTime: Date?
    @State private var failed: Bool = false
    @Binding var tarLocation: URL
    @Binding var path: [SetupStage]
    var body: some View {
        VStack {
            VStack {
                Text("setup.whiskywine.download")
                    .font(.title)
                    .fontWeight(.bold)
                Text("setup.whiskywine.download.subtitle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                VStack {
                    ProgressView(value: fractionProgress, total: 1)
                    HStack {
                        HStack {
                            Text(String(format: String(localized: "setup.whiskywine.progress"),
                                        formatBytes(bytes: completedBytes),
                                        formatBytes(bytes: totalBytes)))
                            + Text(String(" "))
                            + (shouldShowEstimate() ?
                               Text(String(format: String(localized: "setup.whiskywine.eta"),
                                           formatRemainingTime(remainingBytes: totalBytes - completedBytes)))
                               : Text(String()))
                            Spacer()
                        }
                        .font(.subheadline)
                        .monospacedDigit()
                    }
                }
                .padding(.horizontal)
                if failed {
                    Text("setup.whiskywine.fail")
                        .font(.subheadline)
                    HStack {
                        Button("setup.quit") {
                            exit(0)
                        }
                        .keyboardShortcut(.cancelAction)
                        Button("setup.retry") {
                            download()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                Spacer()
            }
            Spacer()
        }
        .frame(width: 400, height: 200)
        .onAppear {
            download()
        }
    }

    func download() {
        failed = false
        if let url = WhiskyWineInstaller.downloadURL {
            downloadTask = URLSession(configuration: .ephemeral).downloadTask(with: url) { url, response, _ in
                // The downloaded file is deleted once this handler returns, so move it first
                var archive: URL?
                if let url = url, (response as? HTTPURLResponse)?.statusCode == 200 {
                    let destination = FileManager.default.temporaryDirectory
                        .appending(path: "WhiskyWine-\(UUID().uuidString).tar.gz")
                    if (try? FileManager.default.moveItem(at: url, to: destination)) != nil {
                        archive = destination
                    }
                }
                let result = archive
                Task { @MainActor in
                    if let result = result {
                        tarLocation = result
                        proceed()
                    } else {
                        failed = true
                    }
                }
            }
            observation = downloadTask?.observe(\.countOfBytesReceived) { task, _ in
                Task {
                    await MainActor.run {
                        let currentTime = Date()
                        let elapsedTime = currentTime.timeIntervalSince(startTime ?? currentTime)
                        if completedBytes > 0 {
                            downloadSpeed = Double(completedBytes) / elapsedTime
                        }
                        totalBytes = task.countOfBytesExpectedToReceive
                        completedBytes = task.countOfBytesReceived
                        fractionProgress = totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) : 0
                    }
                }
            }
            startTime = Date()
            downloadTask?.resume()
        }
    }

    func formatBytes(bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.zeroPadsFractionDigits = true
        return formatter.string(fromByteCount: bytes)
    }

    func shouldShowEstimate() -> Bool {
        let elapsedTime = Date().timeIntervalSince(startTime ?? Date())
        // DateComponentsFormatter throws on infinity, so wait until there is a speed to divide by
        return Int(elapsedTime.rounded()) > 5 && completedBytes != 0 && downloadSpeed > 0
    }

    func formatRemainingTime(remainingBytes: Int64) -> String {
        let remainingTimeInSeconds = Double(remainingBytes) / downloadSpeed

        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        if shouldShowEstimate() {
            return formatter.string(from: TimeInterval(remainingTimeInSeconds)) ?? ""
        } else {
            return ""
        }
    }

    func proceed() {
        path.append(.whiskyWineInstall)
    }
}
