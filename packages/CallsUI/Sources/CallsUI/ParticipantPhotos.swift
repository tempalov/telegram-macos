import Foundation
import InputDataUI
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramMedia
import TelegramMediaImages
import TelegramUtils

final class ParticipantPhotos: LoomBoundLibrary {
    private let context: any AccountContextProtocol
    private let peer: EngineRawPeer
    private let request = MetaDisposable()
    private var videos: [String: TelegramMediaImage.VideoRepresentation] = [:]
    private var players: [String: LoomMediaPlayerLayer] = [:]

    init?(_ arguments: LoomScreenArguments) {
        guard let context = arguments.context, let peer: EngineRawPeer = arguments.native("peer") else { return nil }
        (self.context, self.peer) = (context, peer)
    }

    func attach(_ screen: LoomScreenController) {
        let images = LoomMediaImages.attached(to: screen, current: screen.images, install: { screen.images = $0 })
        images.update(["participantPhoto:-1": profilePhoto()])
        let photos = peerPhotos(context: context, peerId: peer.id, force: true) |> filter { !$0.isEmpty } |> take(1) |> deliverOnMainQueue
        request.set(photos.start(next: { [weak self, weak screen] photos in
            guard let self, let screen else { return }
            for (index, photo) in photos.prefix(10).enumerated() {
                images.update(["participantPhoto:\(index)": self.item(photo.image)])
                self.videos["participantVideo:\(index)"] = photo.image.videoRepresentations.last
            }
            screen.layers = { [weak self] in self?.player($0.style.image) }
            screen.set("videos", .list(photos.map { .bool(!$0.image.videoRepresentations.isEmpty) }))
        }))
    }

    func close() { request.dispose() }

    deinit { request.dispose() }

    private func player(_ name: String) -> LoomMediaPlayerLayer? {
        if let player = players[name] { return player }
        players[name] = videos[name].map { LoomMediaPlayerLayer(context: context, peer: peer, video: $0) }
        return players[name]
    }

    private func profilePhoto() -> LoomMediaImages.Item {
        let representations = peer.profileImageRepresentations
        let id = representations.first?.resource.id.hashValue ?? Int(peer.id.toInt64())
        let image = TelegramMediaImage(imageId: EngineMedia.Id(namespace: 0, id: EngineMedia.Id.Id(id)), representations: representations, immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])
        guard representations.isEmpty else { return item(image) }
        var letters: LoomMediaImages.Item?
        _ = generateEmptyRoundAvatar(CGSize(width: 192, height: 196), peer: peer).start(next: {
            letters = LoomMediaImages.Item(media: image, dimensions: nil, placeholder: $0) { _ in .complete() }
        })
        return letters ?? item(image)
    }

    private func item(_ image: TelegramMediaImage) -> LoomMediaImages.Item {
        let reference = PeerReference(peer).map { ImageMediaReference.avatarList(peer: $0, media: image) } ?? .standalone(media: image)
        return LoomMediaImages.Item(media: image, dimensions: image.representations.last?.dimensions.size) { [context, peer] in
            chatMessagePhoto(account: context.account, imageReference: reference, peer: peer, scale: $0, autoFetchFullSize: true)
        }
    }
}
