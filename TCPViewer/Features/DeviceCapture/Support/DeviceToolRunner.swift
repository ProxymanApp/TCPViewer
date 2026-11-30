//
//  DeviceToolRunner.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation

struct DeviceToolOutput: Equatable {
    var status: Int32
    var standardOutput: Data
    var standardError: String

    var text: String { String(decoding: standardOutput, as: UTF8.self) }
}

/// Runs a device tool (rvictl, devicectl, adb) and collects its output; stderr drains on its own queue so
/// neither pipe can fill up. Blocking: call it from a service's own queue.
enum DeviceToolRunner {
    private static let stderrQueue = DispatchQueue(label: "com.proxyman.tcpviewer.DeviceToolRunner.stderr")
    private static let timeoutQueue = DispatchQueue(label: "com.proxyman.tcpviewer.DeviceToolRunner.timeout")

    /// A tool still running after `timeout` is terminated, e.g. `su` waiting for an answer on the phone.
    static func run(_ executable: String, arguments: [String], timeout: TimeInterval? = nil) -> DeviceToolOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return DeviceToolOutput(status: -1, standardOutput: Data(), standardError: error.localizedDescription)
        }
        if let timeout {
            timeoutQueue.asyncAfter(deadline: .now() + timeout) { [weak process] in
                if process?.isRunning == true { process?.terminate() }
            }
        }

        var errorData = Data()
        let errorDone = DispatchSemaphore(value: 0)
        stderrQueue.async {
            errorData = error.fileHandleForReading.readDataToEndOfFile()
            errorDone.signal()
        }
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        errorDone.wait()
        process.waitUntilExit()
        return DeviceToolOutput(
            status: process.terminationStatus,
            standardOutput: outputData,
            standardError: String(decoding: errorData, as: UTF8.self)
        )
    }
}
