import SwiftUI
import UIKit

struct ImageGallerySheet: View {
    let task: VideoTask
    let imageURLs: [URL]
    let onSaveAllToPhotos: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int = 0

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if imageURLs.isEmpty {
                    Text("没有可预览的图片")
                        .foregroundColor(.white.opacity(0.7))
                } else {
                    TabView(selection: $currentIndex) {
                        ForEach(Array(imageURLs.enumerated()), id: \.offset) { index, url in
                            GeometryReader { geo in
                                if let uiImage = UIImage(contentsOfFile: url.path) {
                                    Image(uiImage: uiImage)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: geo.size.width, height: geo.size.height)
                                } else {
                                    VStack(spacing: 8) {
                                        Image(systemName: "photo")
                                            .font(.largeTitle)
                                            .foregroundColor(.white.opacity(0.6))
                                        Text("图片加载失败")
                                            .font(.caption)
                                            .foregroundColor(.white.opacity(0.6))
                                    }
                                    .frame(width: geo.size.width, height: geo.size.height)
                                }
                            }
                            .tag(index)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: imageURLs.count > 1 ? .always : .never))
                }
            }
            .navigationTitle(imageURLs.count > 1 ? "\(currentIndex + 1) / \(imageURLs.count)" : task.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if currentIndex < imageURLs.count {
                            ShareLink(item: imageURLs[currentIndex]) {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                        Button {
                            onSaveAllToPhotos()
                        } label: {
                            Label(imageURLs.count > 1 ? "全部存相册" : "存相册", systemImage: "photo.badge.plus")
                        }
                    }
                }
            }
        }
    }
}
