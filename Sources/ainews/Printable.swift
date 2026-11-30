/// Remote text made safe to print: control characters (C0, DEL, C1, among them the escape
/// that starts a terminal sequence) and the bidirectional overrides that reorder what a line
/// shows are removed; line breaks and tabs become spaces, so one field stays one line.
func printable(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.compactMap { scalar in
        switch scalar.value {
        case 0x09, 0x0A, 0x0D: " "
        case 0x00...0x1F, 0x7F...0x9F, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: nil
        default: scalar
        }
    }))
}
