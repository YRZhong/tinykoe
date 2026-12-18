import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum WindowScreenshot {
    private static let maxJPEGBytes = 360 * 1024
    private static let maxDimension: CGFloat = 1280

    static func captureActiveWindow(pid: pid_t) async -> String? {
        guard Permissions.screenRecordingGranted else { return nil }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let candidates = content.windows.filter {
                $0.owningApplication?.processID == pid &&
                $0.isOnScreen &&
                $0.windowLayer == 0 &&
                $0.frame.width >= 100 &&
                $0.frame.height >= 80
            }
            // SCShareableContent does not promise any ordering, so pick the
            // app's front-most window by z-order from the window server.
            let frontID = frontmostWindowID(pid: pid)
            guard let window = candidates.first(where: { $0.windowID == frontID }) ?? candidates.first else {
                return nil
            }

            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            let scale = min(1.0, maxDimension / max(window.frame.width, window.frame.height))
            config.width = max(1, Int((window.frame.width * scale).rounded()))
            config.height = max(1, Int((window.frame.height * scale).rounded()))
            config.showsCursor = false

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard let jpeg = encodeJPEGUnderLimit(cgImage) else { return nil }
            Log.context.debug("Screenshot captured: \(jpeg.count) bytes")
            return "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
        } catch {
            Log.context.debug("Screenshot capture failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// `CGWindowListCopyWindowInfo` lists on-screen windows front to back.
    private static func frontmostWindowID(pid: pid_t) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]
        else { return nil }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? CGWindowID
            else { continue }
            return number
        }
        return nil
    }

    /// Lowers JPEG quality first, then really downscales the pixels (drawing
    /// into a smaller bitmap) until the image fits the size budget.
    private static func encodeJPEGUnderLimit(_ image: CGImage) -> Data? {
        var current = image
        for _ in 0..<4 {
            var quality: CGFloat = 0.72
            while quality >= 0.24 {
                if let data = jpegData(current, quality: quality), data.count <= maxJPEGBytes {
                    return data
                }
                quality -= 0.12
            }
            guard let smaller = downscale(current, factor: 0.75) else { return nil }
            current = smaller
        }
        return nil
    }

    private static func jpegData(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func downscale(_ image: CGImage, factor: CGFloat) -> CGImage? {
        let width = max(1, Int(CGFloat(image.width) * factor))
        let height = max(1, Int(CGFloat(image.height) * factor))
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
