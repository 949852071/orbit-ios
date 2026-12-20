import SwiftUI

/// 对话里的图片缩略图：先找手机上的缓存，没有就从电脑上取。点一下全屏看大图。
@MainActor
struct ChatImageView: View {
    let imageId: String
    @ObservedObject var client: BridgeClient
    @State private var image: UIImage?
    @State private var failed = false
    @State private var showViewer = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.25), lineWidth: 0.7))
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    .onTapGesture { showViewer = true }
                    .accessibilityLabel("图片，点一下查看大图")
            } else {
                VStack(spacing: 6) {
                    if failed {
                        Image(systemName: "photo.badge.exclamationmark").font(.title2)
                        Text(client.state == .connected ? "电脑上也没有这张图" : "连上电脑后显示").font(.caption2)
                    } else {
                        ProgressView()
                    }
                }
                .foregroundStyle(.secondary)
                .frame(width: 140, height: 110)
                .glassCard(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture { Task { await load(force: true) } }
            }
        }
        .task(id: imageId) { await load(force: false) }
        .onChange(of: client.state) { _, s in
            if s == .connected, image == nil { Task { await load(force: true) } }
        }
        .fullScreenCover(isPresented: $showViewer) {
            if let image { ImageViewer(image: image) }
        }
    }

    private func load(force: Bool) async {
        if let img = ImageStore.shared.image(imageId) { image = img; return }
        guard client.state == .connected else { failed = true; return }
        failed = false
        do {
            try await client.fetchImage(imageId)
            image = ImageStore.shared.image(imageId)
            failed = image == nil
        } catch {
            failed = true
        }
    }
}

/// 全屏看图：双指缩放、拖动，双击还原，可以分享或存到相册。
struct ImageViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { v in scale = max(1, min(6, lastScale * v)) }
                            .onEnded { _ in
                                lastScale = scale
                                if scale <= 1 { withAnimation { offset = .zero; lastOffset = .zero } }
                            }
                            .simultaneously(with: DragGesture()
                                .onChanged { v in
                                    guard scale > 1 else { return }
                                    offset = CGSize(width: lastOffset.width + v.translation.width,
                                                    height: lastOffset.height + v.translation.height)
                                }
                                .onEnded { v in
                                    if scale > 1 {
                                        lastOffset = offset
                                    } else if v.translation.height > 120 {
                                        dismiss()
                                    }
                                })
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring) {
                            if scale > 1 { scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero }
                            else { scale = 2.5; lastScale = 2.5 }
                        }
                    }
            }
            .background(Color.black.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("关闭")
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("图片", image: Image(uiImage: image))) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
    }
}
