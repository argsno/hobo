import Flutter
import ImageIO
import UIKit

/// iOS 原生 `hobo/image_tiler` 通道实现：基于 `CGImageSource` 局部裁剪超长图切片。
final class HoboImageTiler {
  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "hobo/image_tiler", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any]
      let path = args?["path"] as? String ?? ""
      switch call.method {
      case "probeSize":
        result(self.probeSize(path: path))
      case "decodeRegion":
        let left = (args?["left"] as? NSNumber)?.intValue ?? 0
        let top = (args?["top"] as? NSNumber)?.intValue ?? 0
        let width = (args?["width"] as? NSNumber)?.intValue ?? 0
        let height = (args?["height"] as? NSNumber)?.intValue ?? 0
        DispatchQueue.global(qos: .userInitiated).async {
          let data = self.decodeRegionPng(
            path: path,
            rect: CGRect(x: left, y: top, width: width, height: height)
          )
          DispatchQueue.main.async {
            if let data = data {
              result(FlutterStandardTypedData(bytes: data))
            } else {
              result(nil)
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func probeSize(path: String) -> [String: Int]? {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int,
      let h = props[kCGImagePropertyPixelHeight] as? Int,
      w > 0, h > 0
    else { return nil }
    return ["width": w, "height": h]
  }

  private func decodeRegionPng(path: String, rect: CGRect) -> Data? {
    guard rect.width > 0, rect.height > 0 else { return nil }
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
      let full = CGImageSourceCreateImageAtIndex(src, 0, nil),
      let cropped = full.cropping(to: rect)
    else { return nil }
    return UIImage(cgImage: cropped).pngData()
  }
}
