import SwiftUI

struct ContentView: View {
    @ObservedObject var server: CastServer

    var body: some View {
        VStack(spacing: 0) {
            header
            videoArea
            footer
        }
        .background(Color(red: 0.07, green: 0.09, blue: 0.11).ignoresSafeArea())
    }

    private var header: some View {
        VStack(spacing: 6) {
            Text("局域网投屏 · 接收端")
                .font(.headline)
                .foregroundColor(.white)
            HStack(spacing: 6) {
                Circle()
                    .fill(server.isRunning ? Color.green : Color.gray)
                    .frame(width: 8, height: 8)
                Text(server.statusText)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }

    private var videoArea: some View {
        ZStack {
            Color.black
            VideoView(player: server.player)
            if !server.isRunning {
                VStack(spacing: 8) {
                    Image(systemName: "airplayvideo")
                        .font(.system(size: 42, weight: .light))
                        .foregroundColor(.white.opacity(0.35))
                    Text("点下方「开始接收」，等待发送端连接")
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.45))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Label("本机地址：\(server.localAddress)", systemImage: "wifi")
                Spacer()
                Text("端口 \(Int(CastServer.videoPort))")
            }
            .font(.caption)
            .foregroundColor(.secondary)

            if let line = server.logLines.last {
                Text(line)
                    .font(.caption2)
                    .foregroundColor(.secondary.opacity(0.8))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                server.toggle()
            } label: {
                Text(server.isRunning ? "停止接收" : "开始接收")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(server.isRunning ? Color.red.opacity(0.85) : Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

// 用 PreviewProvider 而不是 #Preview：iOS 16 部署目标下 #Preview 需要 iOS 17 SDK 才可用。
struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(server: CastServer())
            .preferredColorScheme(.dark)
    }
}
