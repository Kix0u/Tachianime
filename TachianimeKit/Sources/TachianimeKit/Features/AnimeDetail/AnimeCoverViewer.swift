import Foundation
import Nuke
import SwiftUI
import UIKit

/// Full screen cover viewer with pinch zoom, share sheet and save to the photo library.
struct AnimeCoverViewer: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let imageURL: URL?

    @State private var uiImage: UIImage?
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var zoomScale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var shareItem: CoverShareItem?
    @State private var notice: String?

    init(title: String, url: URL?) {
        self.title = title
        self.imageURL = url
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
        }
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .bottom) { bottomBar }
        .task {
            await loadImage()
        }
        .sheet(item: $shareItem) { item in
            S6ActivityView(items: [item.image])
        }
        .onDisappear {
            zoomScale = 1
            baseScale = 1
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let uiImage {
            Image(uiImage: uiImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .scaleEffect(zoomScale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    MagnifyGesture(minimumScaleDelta: 0.01)
                        .onChanged { value in
                            zoomScale = min(max(baseScale * value.magnification, 1), 5)
                        }
                        .onEnded { _ in
                            baseScale = zoomScale
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        zoomScale = zoomScale > 1 ? 1 : 2
                        baseScale = zoomScale
                    }
                }
                .animation(.easeInOut(duration: 0.12), value: zoomScale)
        } else if isLoading {
            VStack(spacing: 12) {
                ProgressView()
                    .tint(.white)
                Text("Chargement de la pochette…")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "photo")
                    .font(.system(size: 46, weight: .regular))
                    .foregroundStyle(.white.opacity(0.6))
                Text("Impossible de charger la pochette.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
                if imageURL != nil {
                    Button("Réessayer") {
                        Task { await loadImage() }
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassPill(interactive: true)
                }
            }
        }
    }

    // MARK: - Bars

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .glassPill(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer")

            Spacer(minLength: 8)

            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 200)

            Spacer(minLength: 8)

            if let uiImage {
                Button {
                    shareItem = CoverShareItem(image: uiImage)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .glassPill(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Partager l'image")

                Button {
                    saveImage(uiImage)
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .glassPill(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Enregistrer l'image")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.55), Color.black.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let notice, !notice.isEmpty {
                Text(notice)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassPill()
                    .transition(.opacity)
            }
            if zoomScale > 1 {
                Text("Zoom \(String(format: "%.1f", zoomScale))× · double appui pour réinitialiser")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
            } else {
                Text("Pincez pour zoomer · double appui pour agrandir")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(.bottom, 12)
        .padding(.horizontal, 16)
        .animation(.easeInOut(duration: 0.2), value: notice)
    }

    // MARK: - Actions

    private func loadImage() async {
        guard let imageURL else {
            loadFailed = true
            isLoading = false
            return
        }
        isLoading = uiImage == nil
        loadFailed = false
        do {
            let image = try await ImagePipeline.shared.image(for: imageURL)
            guard !Task.isCancelled else { return }
            uiImage = image
            isLoading = false
        } catch {
            guard !Task.isCancelled else { return }
            loadFailed = true
            isLoading = false
        }
    }

    private func saveImage(_ image: UIImage) {
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        TachiHaptics.success()
        withAnimation(.easeInOut(duration: 0.2)) {
            notice = "Image enregistrée dans la photothèque."
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            withAnimation(.easeInOut(duration: 0.25)) {
                notice = nil
            }
        }
    }
}

private struct CoverShareItem: Identifiable {
    let id = UUID()
    let image: UIImage
}
