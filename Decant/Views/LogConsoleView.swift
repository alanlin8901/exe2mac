import SwiftUI

struct LogConsoleView: View {
    let lines: [ConverterViewModel.LogLine]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if lines.isEmpty {
                        Text("Waiting to package…").foregroundStyle(.white.opacity(0.6))
                    }
                    ForEach(lines) { line in
                        Text(verbatim: line.text).id(line.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.92))
                .padding(12)
            }
            .frame(height: 152)
            .background(Color(red: 0.095, green: 0.105, blue: 0.13), in: RoundedRectangle(cornerRadius: 10))
            .onChange(of: lines.last?.id, initial: true) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }
}
