//
//  BugReportWindowSnapshot.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import AppKit
import UniformTypeIdentifiers

/// A picture of one of TCP Viewer's own windows, as it is on screen, for a bug report. Only that window: not the rest
/// of the screen, not the Report a Bug sheet over it (a sheet is a window of its own).
enum BugReportWindowSnapshot {
    /// The window server's picture of the window, else its views drawn into a bitmap. Taken on the main thread;
    /// `pngData` encodes it on any queue.
    static func image(of window: NSWindow) -> CGImage? {
        if let image = windowServerImage(of: window) { return image }
        guard let view = window.contentView?.superview ?? window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.cgImage
    }

    /// A PNG of the picture.
    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// CGWindowListCreateImage on this app's own window, which needs no Screen Recording permission. The SDK marks it
    /// unavailable in favor of ScreenCaptureKit (which would ask for that permission), so it's looked up at run time.
    private static func windowServerImage(of window: NSWindow) -> CGImage? {
        guard window.windowNumber > 0,
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        let includingWindow: UInt32 = 1 << 3
        let boundsIgnoreFraming: UInt32 = 1 << 0, bestResolution: UInt32 = 1 << 3
        guard let image = create(.null, includingWindow, UInt32(window.windowNumber), boundsIgnoreFraming | bestResolution)?
            .takeRetainedValue(), image.width > 1, image.height > 1 else { return nil }
        return image
    }
}
