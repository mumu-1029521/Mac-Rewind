import SwiftUI

struct WelcomeView: View {
    let canCapture: Bool
    let capture: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                ForEach(0..<60) { minute in
                    if !(46...52).contains(minute) {
                        Capsule().fill(.secondary.opacity(minute.isMultiple(of: 5) ? 0.75 : 0.3))
                            .frame(width: minute.isMultiple(of: 5) ? 2 : 1,
                                   height: minute.isMultiple(of: 5) ? 8 : 4)
                            .offset(y: -45)
                            .rotationEffect(.degrees(Double(minute) * 6))
                    }
                }
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 65, weight: .light))
                    .foregroundStyle(.secondary)
            }.frame(width: 100, height: 100).accessibilityHidden(true)
            Text("记录当前配置").font(.title2.weight(.semibold)).padding(.top, 18)
            Text("保存第一份快照，之后就能对比代理、DNS、启动项和应用版本的变化。快照仅保存在本机。")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                .frame(maxWidth: 340).lineSpacing(3).padding(.top, 8)
            Button("创建基线快照", action: capture)
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!canCapture).padding(.top, 22)
            Text("仅支持恢复符合条件的手动 HTTP / HTTPS 代理。")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 12)
        }
    }
}
