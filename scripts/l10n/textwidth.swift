// Reads JSON [String] on stdin, prints JSON [Int]: each text's width in points in the 13 pt system font, as AppKit lays it out.
import AppKit

let texts = try JSONDecoder().decode([String].self, from: FileHandle.standardInput.readDataToEndOfFile())
let font = NSFont.systemFont(ofSize: 13)
let widths = texts.map { Int(($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up)) }
FileHandle.standardOutput.write(try JSONEncoder().encode(widths))
