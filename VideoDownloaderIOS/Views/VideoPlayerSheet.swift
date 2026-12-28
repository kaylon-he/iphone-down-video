import AVKit
import SwiftUI

struct VideoPlayerSheet: View {
    let task: VideoTask
    let fileURL: URL
    let onSaveToPhotos: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea(edges: .horizontal)
                } else {
                    ProgressView("加载视频中…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color.black)
            .navigationTitle(task.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        ShareLink(item: fileURL) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Button {
                            onSaveToPhotos()
                        } label: {
                            Label("存相册", systemImage: "photo.badge.plus")
                        }
                    }
                }
            }
            .onAppear {
                let p = AVPlayer(url: fileURL)
                self.player = p
                p.play()
            }
            .onDisappear {
                player?.pause()
                player = nil
            }
        }
    }
}
