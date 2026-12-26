import AVFoundation
import Flutter
import UIKit

/// iOS 原生 `hobo/player` 通道实现：
/// - 屏幕常亮 (`isIdleTimerDisabled`)
/// - 窗口亮度读写 (`UIScreen.main.brightness`)
/// - 后台音频会话 (`AVAudioSession(.playback)`)
/// - 视频当前帧提取 (`AVAssetImageGenerator`)
final class HoboPlayer {
  private var savedBrightness: CGFloat?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "hobo/player", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "setKeepScreenOn":
        let args = call.arguments as? [String: Any]
        let enabled = args?["enabled"] as? Bool ?? false
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = enabled
        }
        result(nil)
      case "getBrightness":
        result(Double(UIScreen.main.brightness))
      case "setBrightness":
        let args = call.arguments as? [String: Any]
        let raw = args?["value"] as? NSNumber ?? 0.5
        let clamped = max(0.01, min(1.0, CGFloat(raw.doubleValue)))
        DispatchQueue.main.async {
          if self.savedBrightness == nil {
            self.savedBrightness = UIScreen.main.brightness
          }
          UIScreen.main.brightness = clamped
        }
        result(Double(clamped))
      case "resetBrightness":
        DispatchQueue.main.async {
          if let orig = self.savedBrightness {
            UIScreen.main.brightness = orig
            self.savedBrightness = nil
          }
        }
        result(nil)
      case "getVolume":
        result(Double(AVAudioSession.sharedInstance().outputVolume))
      case "setVolume":
        let args = call.arguments as? [String: Any]
        let raw = args?["value"] as? NSNumber ?? 0.5
        result(max(0.0, min(1.0, raw.doubleValue)))
      case "supportsPip":
        result(false)
      case "enterPip":
        result(false)
      case "setBackgroundAudio":
        let args = call.arguments as? [String: Any]
        let enabled = args?["enabled"] as? Bool ?? false
        do {
          let session = AVAudioSession.sharedInstance()
          if enabled {
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
          } else {
            try session.setActive(false, options: [.notifyOthersOnDeactivation])
          }
        } catch {
          // 忽略会话切换失败，不阻塞播放。
        }
        result(nil)
      case "captureFrame":
        let args = call.arguments as? [String: Any]
        let urlStr = args?["url"] as? String ?? ""
        let posMs = (args?["positionMs"] as? NSNumber)?.int64Value ?? 0
        let headers = args?["headers"] as? [String: String] ?? [:]
        DispatchQueue.global(qos: .userInitiated).async {
          let data = self.captureFramePng(urlString: urlStr, positionMs: posMs, headers: headers)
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

  private func captureFramePng(
    urlString: String,
    positionMs: Int64,
    headers: [String: String]
  ) -> Data? {
    guard let url = URL(string: urlString) else { return nil }
    let asset: AVURLAsset
    if url.isFileURL {
      asset = AVURLAsset(url: url)
    } else {
      asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    let time = CMTime(value: max(0, positionMs), timescale: 1000)
    guard let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) else {
      return nil
    }
    return UIImage(cgImage: cgImage).pngData()
  }
}
