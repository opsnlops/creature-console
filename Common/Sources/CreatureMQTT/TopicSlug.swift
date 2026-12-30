import Foundation

extension String {
    /// This name as one level of an MQTT topic: lowercased, with spaces and slashes as dashes
    /// and other symbols dropped ("CM5 5V" is `cm5-5v`).
    var topicSlug: String {
        let lowered = lowercased()
        var scalars = [String.UnicodeScalarView.Element]()
        var previousSeparator = false

        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                scalars.append(scalar)
                previousSeparator = false
            } else if scalar == "-" || scalar == "_" {
                scalars.append(scalar)
                previousSeparator = true
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar == "/" {
                if !previousSeparator {
                    scalars.append("-")
                    previousSeparator = true
                }
            } else {
                // Skip other symbols entirely
                continue
            }
        }

        let result = String(String.UnicodeScalarView(scalars)).trimmingCharacters(
            in: CharacterSet(charactersIn: "-_"))
        return result.isEmpty ? self : result
    }
}
