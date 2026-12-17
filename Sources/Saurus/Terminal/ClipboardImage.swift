import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ClipboardImage: Sendable {
  private static let types: [UTType] = [.png, .jpeg, .gif, .webP, .heic, .tiff]
  let data: Data

  enum Failure: LocalizedError {
    case invalid, tooLarge
    var errorDescription: String? {
      switch self {
      case .invalid: return "Couldn’t read the pasted image."
      case .tooLarge: return "Image too large to paste. Use Insert File instead."
      }
    }
  }

  // Snapshot the bytes only in response to the user's paste or drop. Never
  // resolve strings, browser URLs or promised files into local paths.
  @MainActor static func read(_ board: NSPasteboard) throws -> Self? {
    let types = types.map { NSPasteboard.PasteboardType($0.identifier) }
    guard let type = board.availableType(from: types) else { return nil }
    guard let data = board.data(forType: type), !data.isEmpty else { throw Failure.invalid }
    guard data.count <= 128 * 1024 * 1024 else { throw Failure.tooLarge }
    return Self(data: data)
  }

  // ImageIO inspects the actual container, independent of the type the
  // clipboard producer advertised. Screenshots often arrive as TIFF only.
  func export(to base: URL) throws -> URL {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let name = CGImageSourceGetType(source), let format = UTType(name as String),
      Self.types.contains(format), let ext = format.preferredFilenameExtension,
      CGImageSourceGetStatus(source) == .statusComplete,
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int,
      let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
    else { throw Failure.invalid }
    let bytes: Data
    if format == .tiff {
      guard w <= 50_000_000 / h else { throw Failure.tooLarge }
      let output = NSMutableData()
      guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
        let writer = CGImageDestinationCreateWithData(
          output, UTType.png.identifier as CFString, 1, nil)
      else { throw Failure.invalid }
      CGImageDestinationAddImage(writer, image, nil)
      guard CGImageDestinationFinalize(writer) else { throw Failure.invalid }
      bytes = output as Data
    } else {
      bytes = data
    }
    let dir = base.appendingPathComponent("Saurus-Paste-\(UUID().uuidString)", isDirectory: true)
    let file = dir.appendingPathComponent("Image").appendingPathExtension(
      format == .tiff ? "png" : ext)
    let fm = FileManager.default
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    guard fm.createFile(atPath: file.path, contents: bytes, attributes: [.posixPermissions: 0o600])
    else {
      try? fm.removeItem(at: dir)
      throw CocoaError(.fileWriteUnknown)
    }
    return file
  }
}
