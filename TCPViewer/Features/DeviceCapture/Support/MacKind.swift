//
//  MacKind.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation
import IOKit

/// What kind of Mac this is, so the device guide draws the right one.
enum MacKind: String, CaseIterable, Sendable {
    case laptop, iMac, mini, studio, pro

    /// From the marketing name ("MacBook Pro (16-inch, M5 Max)"), else the model identifier of an Intel
    /// Mac ("Macmini8,1"; Apple silicon ones are all "MacNN,N"). A laptop when neither tells.
    init(productName: String?, model: String?) {
        let name = productName?.lowercased() ?? ""
        let model = model?.lowercased() ?? ""
        if name.hasPrefix("imac") || model.hasPrefix("imac") {
            self = .iMac
        } else if name.hasPrefix("mac mini") || model.hasPrefix("macmini") {
            self = .mini
        } else if name.hasPrefix("mac studio") {
            self = .studio
        } else if name.hasPrefix("mac pro") || model.hasPrefix("macpro") {
            self = .pro
        } else {
            self = .laptop
        }
    }

    static let current = MacKind(productName: productName(), model: model())

    /// IODeviceTree:/product's name, as System Information shows it (Apple silicon).
    private static func productName() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        guard let data = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Data else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    private static func model() -> String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }
}
