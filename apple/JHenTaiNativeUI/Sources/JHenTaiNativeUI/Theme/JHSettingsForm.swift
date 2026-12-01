import SwiftUI

/// macOS's automatic Form style uses a centered two-column grid. These pages
/// contain navigation rows and long descriptions, so use a scrolling grouped
/// form consistently, including forms presented in sheets.
struct JHSettingsForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(macOS)
        Form { content }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #else
        Form { content }
        #endif
    }
}

extension View {
    func jhSettingsSheet() -> some View {
        #if os(macOS)
        self.frame(minWidth: 480, idealWidth: 600, minHeight: 420, idealHeight: 640)
        #else
        self
        #endif
    }
}
