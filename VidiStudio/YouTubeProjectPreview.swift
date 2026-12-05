import AppKit
import Foundation

struct YouTubeProjectPreview {
    let video: YouTubeVideo
    let thumbnail: NSImage
}

private struct YouTubeOEmbedMetadata: Decodable {
    let title: String
}

enum YouTubeProjectPreviewError: LocalizedError {
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Enter a valid YouTube video link."
        }
    }
}

@MainActor
enum YouTubeProjectPreviewFetcher {
    static func fetch(_ rawURL: String) async throws -> YouTubeProjectPreview {
        guard let videoID = StudioModel.youtubeVideoID(from: rawURL) else {
            throw YouTubeProjectPreviewError.invalidURL
        }
        let video = try await YouTubeService.shared.video(videoID)
        try video.requireAvailable()

        let placeholder = NSImage(systemSymbolName: "film", accessibilityDescription: "Video")!
        guard let url = video.safeThumbnailURL,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let thumbnail = NSImage(data: data) else {
            return YouTubeProjectPreview(video: video, thumbnail: placeholder)
        }
        return YouTubeProjectPreview(video: video, thumbnail: thumbnail)
    }
}
