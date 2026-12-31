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
            Text("还没有快照").font(.title2.weight(.semibold)).padding(.top, 18)
            Text("代理、DNS、启动项和应用版本仅保存在本机。")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                .frame(maxWidth: 300).lineSpacing(3).padding(.top, 8)
            Button("创建基线快照", action: capture)
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!canCapture).padding(.top, 22)
        }
    }
}
