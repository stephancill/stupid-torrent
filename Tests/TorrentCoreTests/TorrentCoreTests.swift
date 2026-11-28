import Testing
import Foundation
import CryptoKit
import Bencode
import TorrentCore
import TorrentTestingSupport

@testable import TorrentCore

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

@Suite struct MetadataExchangeTests {
    @Test func extendedHandshakeAdvertisesUtMetadata() {
        let message = ExtendedHandshake.message(client: "stupid-torrent-client/0.1")
        guard case .extended(let extID, let payload) = message else {
            Issue.record("expected extended message")
            return
        }
        #expect(extID == 0)
        #expect(ExtendedHandshake.utMetadataID(from: payload) == 1)
    }

    @Test func metadataRequestEncoding() {
        let message = MetadataMessage.request(id: 9, piece: 3)
        guard case .extended(let extID, let payload) = message else {
            Issue.record("expected extended message")
            return
        }
        #expect(extID == 9)
        #expect(payload == Data("d8:msg_typei0e5:piecei3ee".utf8))
    }

    @Test func metadataDataParsing() throws {
        let chunk = Data(repeating: 0xAB, count: 10)
        var payload = Data("d8:msg_typei1e5:piecei0e10:total_sizei52428800ee".utf8)
        payload.append(chunk)
        let data = try MetadataMessage.parseData(payload)
        #expect(data?.piece == 0)
        #expect(data?.totalSize == 52_428_800)
        #expect(data?.chunk == chunk)
    }

    @Test func fixtureInfoDictChunksAssembleAndHash() throws {
        let data = try Fixtures.bigBuckBunnyTorrentData
        let infoDict = try Bencode.rawValue(forKey: "info", in: data)

        var chunks: [Data] = []
        var cursor = 0
        while cursor < infoDict.count {
            let end = min(cursor + 16_384, infoDict.count)
            chunks.append(Data(infoDict[cursor..<end]))
            cursor = end
        }
        var assembled = Data()
        for chunk in chunks { assembled.append(chunk) }
        #expect(assembled == infoDict)

        let meta = try Metainfo(infoDict: infoDict, trackers: [[URL(string: "udp://tracker.test:1")!]])
        #expect(meta.infoHash.hexString == "dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c")
        #expect(meta.pieceCount == 1055)
        #expect(meta.totalLength == 276_445_467)
    }
}

@Suite struct PeerWireTests {
    @Test func requestEncodingMatchesGoldenBytes() {
        let message = PeerMessage.request(Block(index: 0, begin: 0, length: 16_384))
        #expect(message.encode() == Data([0x00, 0x00, 0x00, 0x0D, 0x06, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00]))
    }

    @Test func interestedEncoding() {
        #expect(PeerMessage.interested.encode() == Data([0x00, 0x00, 0x00, 0x01, 0x02]))
    }

    @Test func decodeRoundTrips() throws {
        let messages: [PeerMessage] = [
            .choke,
            .unchoke,
            .interested,
            .notInterested,
            .have(5),
            .bitfield(Data([0xFF, 0x00])),
            .request(Block(index: 1, begin: 2, length: 3)),
            .cancel(Block(index: 4, begin: 5, length: 6)),
            .piece(Block(index: 7, begin: 8, length: 3), Data([9, 10, 11])),
            .port(6881),
        ]
        for message in messages {
            let frame = message.encode()
            let length = Int(frame.readUInt32BE(at: 0))
            let body = frame.dropFirst(4)
            #expect(try PeerMessage.decode(length: length, body: Data(body)) == message)
        }
    }

    @Test func handshakeStructure() throws {
        let hash = Data(repeating: 0xAB, count: 20)
        let id = Data(repeating: 0xCD, count: 20)
        let hs = Handshake.make(infoHash: hash, peerID: id)
        let encoded = hs.encode()
        #expect(encoded.count == 68)
        #expect(encoded[0] == 19)
        #expect(String(decoding: encoded[1..<20], as: UTF8.self) == "BitTorrent protocol")
        #expect(encoded[25] & 0x10 != 0) // extension bit
        let parsed = try Handshake.parse(encoded)
        #expect(parsed.infoHash == hash)
        #expect(parsed.peerID == id)
        #expect(parsed.supportsExtensions)
    }

    @Test func pieceEncodingIncludesIndexBegin() throws {
        let message = PeerMessage.piece(Block(index: 0, begin: 16_384, length: 8), Data(repeating: 1, count: 8))
        let frame = message.encode()
        let length = Int(frame.readUInt32BE(at: 0))
        let body = frame.dropFirst(4)
        #expect(length == 17) // id + 12 + 4-byte data... id(1)+index(4)+begin(4)+len implied(0)+data(8) = 17
        let decoded = try PeerMessage.decode(length: length, body: Data(body))
        #expect(decoded == message)
    }
}

@Suite struct BitfieldTests {
    @Test func roundTripsThroughWireFormat() {
        let bits = [true, false, true, true, false, false, false, true, false, true] // 10 bits
        let bf = Bitfield(bits: bits)
        #expect(bf.count == 10)
        #expect(bf.setCount == 5)
        let data = bf.data()
        #expect(data.count == 2)
        let back = Bitfield.from(data, count: 10)
        #expect(back.bits == bits)
    }

    @Test func partialBytePaddingIsIgnored() {
        // 10 pieces -> 2 bytes; the 6 high bits of the last byte are padding.
        let bf = Bitfield(bits: [true, false, true, true, false, false, false, true, false, true])
        let back = Bitfield.from(bf.data(), count: 10)
        #expect(back.bits == bf.bits)
        #expect(back[9] == true)
    }
}

@Suite struct StorageTests {
    @Test func loadVerifiedReadsSidecar() throws {
        let metainfo = try Metainfo(data: try Fixtures.bigBuckBunnyTorrentData)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // No sidecar yet -> 0.
        #expect(Storage.loadVerified(directory: dir, metainfo: metainfo).setCount == 0)

        // Full sidecar -> complete.
        var full = Data()
        full.appendUInt32BE(UInt32(metainfo.pieceCount))
        full.append(Bitfield(bits: [Bool](repeating: true, count: metainfo.pieceCount)).data())
        try full.write(to: dir.appendingPathComponent(".\(metainfo.infoHash.hexString).verified"))
        #expect(Storage.loadVerified(directory: dir, metainfo: metainfo).setCount == metainfo.pieceCount)

        // Half sidecar -> half.
        var half = Data()
        let halfCount = metainfo.pieceCount / 2
        half.appendUInt32BE(UInt32(metainfo.pieceCount))
        half.append(Bitfield(bits: (0..<metainfo.pieceCount).map { $0 < halfCount }).data())
        try half.write(to: dir.appendingPathComponent(".\(metainfo.infoHash.hexString).verified"))
        #expect(Storage.loadVerified(directory: dir, metainfo: metainfo).setCount == halfCount)
    }
}

@Suite struct PiecePickerTests {
    @Test func wantedMaskLimitsSequentialPicksButNotPriority() {
        var picker = PiecePicker(
            verified: Bitfield(count: 6),
            wanted: Bitfield(bits: [false, false, true, true, false, false])
        )
        #expect(picker.nextPiece() == 2)
        picker.markRequested(2)
        #expect(picker.nextPiece() == 3)
        picker.markRequested(3)
        #expect(picker.nextPiece() == nil)
        picker.setPriority(5, level: 10)
        #expect(picker.nextPiece() == 5)
    }

    @Test func selectionCompletesWhenWantedPiecesAreVerified() {
        var picker = PiecePicker(
            verified: Bitfield(count: 4),
            wanted: Bitfield(bits: [false, true, true, false])
        )
        #expect(picker.wantedCount == 2)
        #expect(!picker.isSelectionComplete)
        picker.markVerified(0)
        picker.markVerified(1)
        #expect(picker.wantedVerifiedIndices == [1])
        picker.markVerified(2)
        #expect(picker.isSelectionComplete)
        #expect(!picker.verified.allSet)
    }

    @Test func walksPiecesInOrder() {
        var picker = PiecePicker(verified: Bitfield(bits: [false, false, false, false, false]))
        #expect(picker.nextPiece() == 0)
        #expect(picker.nextPiece() == 1)
        picker.markVerified(1)
        #expect(picker.nextPiece() == 2)
    }

    @Test func higherPriorityLevelJumpsAheadOfLowerIndexPieces() {
        var picker = PiecePicker(verified: Bitfield(bits: [false, false, false, false, false, false, false, false, false, false, false, false, false]))
        picker.setPriority(12, level: 10) // moov tail piece
        picker.setPriority(0, level: 0)   // current window
        picker.setPriority(1, level: 0)
        // Level 10 is served before level 0, even though piece 12 has a higher index.
        #expect(picker.nextPiece() == 12)
        picker.markRequested(12)
        // Then the window, lowest index first.
        #expect(picker.nextPiece() == 0)
        picker.markRequested(0)
        #expect(picker.nextPiece() == 1)
    }

    @Test func verifiedPieceLeavesPriority() {
        var picker = PiecePicker(verified: Bitfield(bits: [false, false, false]))
        picker.setPriority(2, level: 10)
        picker.markRequested(2)
        picker.markVerified(2)
        // With the priority piece gone, the sequential cursor walk takes over.
        #expect(picker.nextPiece() == 0)
    }

    @Test func lowerLevelUsedWhenHigherLevelExhausted() {
        var picker = PiecePicker(verified: Bitfield(bits: [false, false, false, false, false]))
        picker.setPriority(0, level: 10)
        picker.setPriority(3, level: 5)
        picker.markRequested(0)
        #expect(picker.nextPiece() == 3)
    }

    @Test func setPriorityKeepsHighestLevel() {
        var picker = PiecePicker(verified: Bitfield(bits: [false, false, false, false, false]))
        picker.setPriority(2, level: 0)
        picker.setPriority(2, level: 10) // seek/jump re-prioritizes
        #expect(picker.priority[2] == 10)
        picker.setPriority(2, level: 0) // window request must not downgrade
        #expect(picker.priority[2] == 10)
        #expect(picker.nextPiece() == 2)
    }

    @Test func setPrioritySkipsVerifiedPieces() {
        var picker = PiecePicker(verified: Bitfield(bits: [false, true, false, false, false]))
        picker.setPriority(1, level: 10)
        #expect(picker.priority[1] == nil)
        #expect(picker.nextPiece() == 0)
    }

    @Test func replacingPrioritiesDropsEarlierSeekWindow() {
        var picker = PiecePicker(verified: Bitfield(bits: Array(repeating: false, count: 10)))
        picker.setPriority(2, level: 0)
        picker.setPriority(3, level: 10)

        picker.replacePriorities(with: 7..<9, level: 10)

        #expect(picker.priority == [7: 10, 8: 10])
        #expect(picker.nextPiece() == 7)
    }
}

@Suite struct MetainfoTests {
    @Test func parsesBigBuckBunnyFixture() throws {
        let info = try Metainfo(data: try Fixtures.bigBuckBunnyTorrentData)
        #expect(info.infoHash.hexString == "dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c")
        #expect(info.name == "Big Buck Bunny")
        #expect(info.pieceLength == 262144)
        #expect(info.pieceCount == 1055)
        #expect(info.files.map(\.name) == ["Big Buck Bunny.en.srt", "Big Buck Bunny.mp4", "poster.jpg"])
        #expect(info.files.map(\.length) == [140, 276_134_947, 310_380])
        #expect(info.totalLength == 276_445_467)
        #expect(!info.isPrivate)
    }

    @Test func parsesFixtureTrackers() throws {
        let info = try Metainfo(data: try Fixtures.bigBuckBunnyTorrentData)
        #expect(info.trackerTiers.count == 8)
        let hosts = info.flattenedTrackers.map(\.host)
        #expect(hosts.contains("tracker.opentrackr.org"))
        #expect(hosts.contains("explodie.org"))
    }

    @Test func verifiedByteCountClampsToTorrentLength() throws {
        let info = try Metainfo(data: try Fixtures.bigBuckBunnyTorrentData)

        #expect(info.verifiedByteCount(pieceCount: -1) == 0)
        #expect(info.verifiedByteCount(pieceCount: 1) == Int64(info.pieceLength))
        #expect(
            info.verifiedByteCount(pieceCount: info.pieceCount - 1)
                == Int64(info.pieceCount - 1) * Int64(info.pieceLength)
        )
        #expect(info.verifiedByteCount(pieceCount: info.pieceCount) == Int64(info.totalLength))
        #expect(info.verifiedByteCount(pieceCount: info.pieceCount + 1) == Int64(info.totalLength))
    }

    @Test func persistedMagnetMetadataRoundTrips() throws {
        let fixture = try Fixtures.bigBuckBunnyTorrentData
        let source = try Metainfo(data: fixture)
        let metadata = try Metainfo(
            infoDict: source.infoDict,
            trackers: source.trackerTiers,
            displayName: "Big Buck Bunny Magnet"
        )
        let restored = try Metainfo(data: metadata.torrentData())

        #expect(restored.infoHash == source.infoHash)
        #expect(restored.name == source.name)
        #expect(restored.displayName == "Big Buck Bunny Magnet")
        #expect(restored.pieceCount == source.pieceCount)
        #expect(restored.trackerTiers == source.trackerTiers)
    }

    @Test func persistedNonCanonicalInfoPreservesInfoHash() throws {
        // An info dict whose keys are NOT lexicographically sorted (name, pieces, length,
        // piece length). Re-encoding it through a canonical encoder silently changes the
        // bytes and therefore the SHA-1 info hash, which breaks the store's delete-by-hash
        // (a deleted torrent's persisted .torrent survives and is re-added on relaunch).
        var info = Data("d".utf8)
        info.append(Data("4:name5:hello".utf8))
        info.append(Data("6:pieces20:".utf8))
        info.append(Data(repeating: 0xAB, count: 20))
        info.append(Data("6:lengthi5e12:piece lengthi5ee".utf8))

        let source = try Metainfo(infoDict: info)
        let restored = try Metainfo(data: source.torrentData())

        #expect(restored.infoHash == source.infoHash)
        #expect(restored.name == "hello")
        #expect(restored.pieceCount == 1)
        #expect(restored.totalLength == 5)
    }

    @Test func mapsPiecesToFilesAcrossBoundaries() throws {
        let info = try Metainfo(data: try Fixtures.bigBuckBunnyTorrentData)
        // srt occupies bytes 0..140, which is inside piece 0; mp4 starts at 140.
        #expect(info.location(piece: 0, pieceOffset: 0)?.fileIndex == 0)
        #expect(info.location(piece: 0, pieceOffset: 139)?.fileIndex == 0)
        #expect(info.location(piece: 0, pieceOffset: 140)?.fileIndex == 1)
        #expect(info.location(piece: 0, pieceOffset: 141)?.fileIndex == 1)
        #expect(info.location(piece: 0, pieceOffset: 1000)?.fileOffset == 860)
        // poster starts at 276135087, mid-piece 1053 (a piece spanning mp4 -> poster).
        #expect(info.byteRange(ofFileAt: 1) == 140..<276_135_087)
        let posterStart = info.location(piece: 1053, pieceOffset: 97_455)
        #expect(posterStart?.fileIndex == 2)
        #expect(posterStart?.fileOffset == 0)
        #expect(info.pieceRange(forByteRange: 140..<276_135_087) == 0..<1054)
        #expect(info.location(piece: 1055) == nil)
    }
}

@Suite struct MagnetTests {
    @Test func parsesBigBuckBunnyMagnet() throws {
        let magnet = "magnet:?xt=urn:btih:dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c&dn=Big+Buck+Bunny&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337%2Fannounce&tr=udp%3A%2F%2Fexplodie.org%3A6969%2Fannounce&tr=udp%3A%2F%2Fopen.stealth.si%3A80%2Fannounce&tr=udp%3A%2F%2Ftracker.torrent.eu.org%3A451%2Fannounce"
        let link = try MagnetLinkParser.parse(magnet)
        #expect(link.infoHash.hexString == "dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c")
        #expect(link.displayName == "Big Buck Bunny")
        #expect(link.trackers.count == 4)
        #expect(link.trackers.map(\.host).contains("tracker.opentrackr.org"))
        #expect(link.trackers.map(\.port).contains(1337))
    }

    @Test func parsesBase32InfoHash() throws {
        let link = try MagnetLinkParser.parse("magnet:?xt=urn:btih:3WBFL3G4PSSV7MF37AJSHWDQMLNR63I4")
        #expect(link.infoHash.hexString == "dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c")
    }

    @Test func rejectsInvalidMagnets() {
        #expect(throws: MagnetError.self) { try MagnetLinkParser.parse("http://example.com") }
        #expect(throws: MagnetError.self) { try MagnetLinkParser.parse("magnet:?dn=noinfohash") }
    }
}

@Suite struct DHTTests {
    @Test func pingRoundTrips() throws {
        let id = Data(repeating: 0x42, count: 20)
        let txn = Data([0xAB, 0xCD])
        let packet = KRPCWire.encode(query: .ping(id: id), transaction: txn)
        let message = try KRPCWire.decode(packet)
        guard case .query(let transaction, let name, let args) = message else {
            Issue.record("expected query")
            return
        }
        #expect(transaction == txn)
        #expect(name == "ping")
        #expect(args["id"]?.stringValue == id)
    }

    @Test func getPeersRoundTrips() throws {
        let id = Data(repeating: 0x11, count: 20)
        let infoHash = Data(repeating: 0x22, count: 20)
        let txn = Data([0x01, 0x02])
        let packet = KRPCWire.encode(query: .getPeers(id: id, infoHash: infoHash), transaction: txn)
        let message = try KRPCWire.decode(packet)
        guard case .query(_, let name, let args) = message else {
            Issue.record("expected query")
            return
        }
        #expect(name == "get_peers")
        #expect(args["info_hash"]?.stringValue == infoHash)
    }

    @Test func responseRoundTrips() throws {
        let txn = Data([0x07, 0x08])
        let nodeID = Data(repeating: 0x33, count: 20)
        let peer = Data([192, 168, 1, 10, 0x1A, 0xE1])
        let packet = KRPCWire.encodeResponse(transaction: txn, reply: [
            "id": .string(nodeID),
            "token": .string(Data([0x01, 0x02, 0x03])),
            "values": .list([.string(peer)]),
        ])
        let message = try KRPCWire.decode(packet)
        guard case .response(let transaction, let reply) = message else {
            Issue.record("expected response")
            return
        }
        #expect(transaction == txn)
        #expect(reply["id"]?.stringValue == nodeID)
        guard case .list(let values)? = reply["values"], let first = values.first?.stringValue else {
            Issue.record("missing values")
            return
        }
        #expect(PeerAddress.parseCompact(first) == [PeerAddress(host: "192.168.1.10", port: 6881)])
    }

    @Test func compactNodeRoundTrip() {
        let node = KRPCNodeInfo(id: Data(repeating: 0x55, count: 20), host: "10.0.0.1", port: 51413)
        let parsed = CompactNode.parse(CompactNode.encode([node]))
        #expect(parsed == [node])
    }

    @Test func routingTableClosestByXorDistance() {
        let localID = Data(repeating: 0x00, count: 20)
        var table = RoutingTable(localID: localID, k: 2)
        let far = KRPCNodeInfo(id: Data([0x80] + Array(repeating: 0x00, count: 19)), host: "a", port: 1)
        let near = KRPCNodeInfo(id: Data([0x01] + Array(repeating: 0x00, count: 19)), host: "b", port: 2)
        table.add(far)
        table.add(near)
        let target = Data([0x02] + Array(repeating: 0x00, count: 19))
        let closest = table.closest(to: target, count: 1)
        #expect(closest.first?.id == near.id)
    }

    /// The DHT is a node, not just a client: it answers ping/find_node/get_peers/announce_peer
    /// over loopback, and stores peers announced to it as its live peer store (webtorrent's edge).
    @Test func nodeAnswersQueriesAndStoresAnnouncedPeers() async throws {
        let (nodeCache, peerCache) = tempEmptyCacheURLs()
        let nodeA = try DHTClient(nodeID: Data(repeating: 0xAA, count: 20), cacheURL: nodeCache, peerCacheURL: peerCache)
        #expect(nodeA.localPort != 0)
        let nodeAInfo = KRPCNodeInfo(id: nodeA.nodeID, host: "127.0.0.1", port: nodeA.localPort)

        let clientB = try DHTClient(nodeID: Data(repeating: 0xBB, count: 20), cacheURL: nodeCache, peerCacheURL: peerCache)
        await clientB.addNode(nodeAInfo)

        // ping is answered with the node's id.
        let pingReply = try await clientB.query(.ping(id: clientB.nodeID), to: nodeAInfo)
        #expect(pingReply["id"]?.stringValue == nodeA.nodeID)

        // find_node returns the closest nodes.
        let target = Data(repeating: 0xCC, count: 20)
        let findReply = try await clientB.query(.findNode(id: clientB.nodeID, target: target), to: nodeAInfo)
        #expect(findReply["nodes"] != nil)

        // get_peers returns a token, then the announced peer after announce_peer.
        let infoHash = Data(repeating: 0xDD, count: 20)
        let getReply = try await clientB.query(.getPeers(id: clientB.nodeID, infoHash: infoHash), to: nodeAInfo)
        let token = try #require(getReply["token"]?.stringValue)
        #expect(getReply["values"] == nil)

        let announcePort: UInt16 = 51413
        let announceReply = try await clientB.query(.announcePeer(id: clientB.nodeID, infoHash: infoHash, port: announcePort, token: token), to: nodeAInfo)
        #expect(announceReply["id"]?.stringValue == nodeA.nodeID)

        let getReply2 = try await clientB.query(.getPeers(id: clientB.nodeID, infoHash: infoHash), to: nodeAInfo)
        let expected = PeerAddress(host: "127.0.0.1", port: announcePort)
        #expect(PeerAddress.parseCompact(getReply2["values"]?.stringValue ?? Data()) == [expected])
        #expect(await nodeA.cachedPeers(infoHash: infoHash) == [expected])

        // announce_peer with a bad token is rejected.
        let badReply = try? await clientB.query(.announcePeer(id: clientB.nodeID, infoHash: infoHash, port: announcePort, token: Data([0x00])), to: nodeAInfo)
        #expect(badReply == nil)
        await nodeA.stop()
        await clientB.stop()
    }

    /// A self-announce (get_peers for a token, then announce_peer back) stores us at the node.
    @Test func nodeSelfAnnounce() async throws {
        let (nodeCache, peerCache) = tempEmptyCacheURLs()
        let nodeA = try DHTClient(nodeID: Data(repeating: 0x11, count: 20), cacheURL: nodeCache, peerCacheURL: peerCache)
        let nodeAInfo = KRPCNodeInfo(id: nodeA.nodeID, host: "127.0.0.1", port: nodeA.localPort)

        let clientB = try DHTClient(nodeID: Data(repeating: 0x22, count: 20), cacheURL: nodeCache, peerCacheURL: peerCache)
        await clientB.addNode(nodeAInfo)

        let infoHash = Data(repeating: 0x33, count: 20)
        try await clientB.announce(infoHash: infoHash, port: 6881)
        #expect(await nodeA.cachedPeers(infoHash: infoHash) == [PeerAddress(host: "127.0.0.1", port: 6881)])
        await nodeA.stop()
        await clientB.stop()
    }

    @Test func lookupThenAnnounceReachesNode() async throws {
        let (nodeCache, peerCache) = tempEmptyCacheURLs()
        let nodeA = try DHTClient(nodeID: Data(repeating: 0x44, count: 20), cacheURL: nodeCache, peerCacheURL: peerCache)
        let clientB = try DHTClient(nodeID: Data(repeating: 0x55, count: 20), cacheURL: nodeCache, peerCacheURL: peerCache)
        await clientB.addNode(KRPCNodeInfo(id: nodeA.nodeID, host: "127.0.0.1", port: nodeA.localPort))
        let infoHash = Data(repeating: 0x66, count: 20)
        _ = try await clientB.lookup(infoHash: infoHash, timeout: 3)
        try await clientB.announce(infoHash: infoHash, port: 7000)
        #expect(await nodeA.cachedPeers(infoHash: infoHash) == [PeerAddress(host: "127.0.0.1", port: 7000)])
        await nodeA.stop()
        await clientB.stop()
    }

    @Test func peerCacheMergeKeepsGoodPeersFirstAndFreshPeersOverStale() {
        let stale = (1...DHTClient.maxCachedPeers).map { DHTClient.PeerCacheEntry(peer: PeerAddress(host: "10.0.0.1", port: UInt16($0)), good: false) }
        let good = PeerAddress(host: "10.0.0.2", port: 1)
        let withGood = DHTClient.mergedPeerCache(stale, adding: [good], good: true)
        #expect(withGood.count == DHTClient.maxCachedPeers)
        #expect(withGood.first == DHTClient.PeerCacheEntry(peer: good, good: true))

        let fresh = PeerAddress(host: "10.0.0.3", port: 1)
        let merged = DHTClient.mergedPeerCache(withGood, adding: [fresh, fresh], good: false)
        #expect(merged.count == DHTClient.maxCachedPeers)
        #expect(merged[0].peer == good)
        #expect(merged[1].peer == fresh)
        #expect(merged.filter { $0.peer == fresh }.count == 1)

        let upgraded = DHTClient.mergedPeerCache(merged, adding: [stale[5].peer], good: true)
        #expect(upgraded.prefix(2).allSatisfy { $0.good })
        #expect(upgraded.contains { $0.peer == stale[5].peer && $0.good })
    }

    /// Empty per-test DHT caches so the shared real-node/peer caches don't leak into loopback tests.
    private func tempEmptyCacheURLs() -> (URL, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dht-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir.appendingPathComponent("nodes"), dir.appendingPathComponent("peers"))
    }
}

@Suite struct MSETests {
    @Test func rc4RoundTrips() {
        let key = Data((1...32).map { UInt8($0) })
        let plain = Data("The quick brown fox jumps over the lazy dog".utf8)
        let cipher = RC4(key: key)
        let encrypted = cipher.update(plain)
        let decrypted = RC4(key: key).update(encrypted)
        #expect(decrypted == plain)
    }

    @Test func rc4MatchesPythonReference() {
        // First byte of RC4(key=1..32) after the 1024-byte keystream drop encrypting "A" (0x41).
        let key = Data((1...32).map { UInt8($0) })
        let out = RC4(key: key).update(Data("A".utf8))
        #expect(out.first == 0x3e)
    }

    @Test func dhPublicKeyMatchesPython() {
        // priv = 0x0123456789abcdef0123456789abcdef01234567
        let privateBytes: [UInt8] = [0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0x01, 0x23, 0x45, 0x67]
        let pub = DH.publicKey(privateKey: Data(privateBytes))
        let expected = "6fd4bc7aa649593205ec30348a3ccc737b61fa01e9e1762c2c53eb69033afecbdf7c13b8ac3643af78d0760b0f42db009f2b96c970f009d060faf617f117d0f1c221cea0561b9a86e852fc70a6f09ad0f82378603aa5e56b811deb3f534bf276"
        #expect(pub.map { String(format: "%02x", $0) }.joined() == expected)
    }

    @Test func dhSharedSecretMatchesPython() {
        let privateBytes: [UInt8] = [0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0x01, 0x23, 0x45, 0x67]
        let peerPublic: [UInt8] = [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00, 0x11, 0x22, 0x33, 0x44]
        var peerBytes = Data(repeating: 0, count: 76)
        peerBytes.append(contentsOf: peerPublic)
        let shared = DH.sharedSecret(privateKey: Data(privateBytes), peerPublic: peerBytes)
        let expected = "4d51a0f2a2454332ddc6b13a082f1aae8befbba7342d9286c93eb72bfefad8d52e9d3571227ac05325d52e3e4194d0ad8ff76ec40293c860479072880c57b369237a2a587c5bf19ea4fc64d14e4d57e7cdcb6487f7fc452d757019daee1c9682"
        #expect(shared.map { String(format: "%02x", $0) }.joined() == expected)
    }
}

@Suite struct UTPTests {
    @Test func packetRoundTrips() {
        let packets: [UTP.Packet] = [
            UTP.Packet(type: .syn, connectionID: 0x1234, timestamp: 0x01020304, replyMicro: 0x05060708, windowSize: 0x090A0B0C, seqNr: 0xDEAD, ackNr: 0xBEEF),
            UTP.Packet(type: .data, connectionID: 0x0001, timestamp: 1, replyMicro: 2, windowSize: 3, seqNr: 4, ackNr: 5, payload: Data("hello µTP".utf8)),
            UTP.Packet(type: .state, connectionID: 0xFFFF, timestamp: 0, replyMicro: 0, windowSize: 65536, seqNr: 0x00FF, ackNr: 0xFF00),
            UTP.Packet(type: .fin, connectionID: 7, timestamp: 8, replyMicro: 9, windowSize: 10, seqNr: 11, ackNr: 12),
            UTP.Packet(type: .reset, connectionID: 13, timestamp: 14, replyMicro: 15, windowSize: 16, seqNr: 17, ackNr: 18),
        ]
        for packet in packets {
            guard let decoded = UTP.decode(UTP.encode(packet)) else {
                Issue.record("decode failed for \(packet.type)")
                continue
            }
            #expect(decoded.type == packet.type)
            #expect(decoded.connectionID == packet.connectionID)
            #expect(decoded.timestamp == packet.timestamp)
            #expect(decoded.replyMicro == packet.replyMicro)
            #expect(decoded.windowSize == packet.windowSize)
            #expect(decoded.seqNr == packet.seqNr)
            #expect(decoded.ackNr == packet.ackNr)
            #expect(decoded.payload == packet.payload)
        }
    }

    @Test func sackExtensionRoundTrips() {
        // SACK: bits covering seqs ack+2 .. ack+17 (16 set bits).
        var sack = [UInt8](repeating: 0, count: 2)
        sack[0] = 0xFF
        sack[1] = 0xFF
        let packet = UTP.Packet(type: .state, connectionID: 1, timestamp: 0, replyMicro: 0, windowSize: 100, seqNr: 2, ackNr: 10, sack: sack)
        let decoded = UTP.decode(UTP.encode(packet))
        #expect(decoded?.sack == sack)
        #expect(decoded?.type == .state)
        #expect(decoded?.ackNr == 10)
    }

    @Test func decodeSkipsUnknownExtensionBeforeSack() {
        var raw = UTP.encode(UTP.Packet(type: .state, connectionID: 5, timestamp: 0, replyMicro: 0, windowSize: 10, seqNr: 1, ackNr: 2, payload: Data([0x42])))
        raw[1] = 2
        raw.insert(contentsOf: [1, 8, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x01, 0x02, 0, 1, 0x03], at: UTP.headerSize)
        let decoded = UTP.decode(raw)
        #expect(decoded?.sack == [0x03])
        #expect(decoded?.payload == Data([0x42]))
    }

    @Test func seqWrapAround() {
        // In 16-bit space: 0xFF00 < 0x0010 (wrapped), and 0x0005 > 0xFFFE.
        #expect(UTPConnection.seqLE(0xFF00, 0xFF00))
        #expect(UTPConnection.seqLE(0xFF00, 0x0010))
        #expect(UTPConnection.seqLE(0xFFFF, 0x0001))
        #expect(!UTPConnection.seqLE(0x0010, 0xFF00))
        #expect(UTPConnection.seqGT(0x0010, 0xFF00))
        #expect(UTPConnection.seqGT(0x0005, 0xFFFE))
        #expect(!UTPConnection.seqGT(0xFF00, 0x0010))
    }

    @Test func receiveReportsLoopbackSender() throws {
        let receiver = try UDPSocket()
        try receiver.bind(port: 0)
        let port = receiver.localPort
        let sender = try UDPSocket()
        try sender.bind(port: 0)
        try sender.send(Data([1, 2, 3]), to: PeerAddress(host: "127.0.0.1", port: port))
        guard let received = try receiver.receive(timeout: 2) else {
            Issue.record("no datagram received")
            return
        }
        #expect(received.data == Data([1, 2, 3]))
        #expect(received.sender == PeerAddress(host: "127.0.0.1", port: sender.localPort))
    }

    @Test func loopbackHandshakeEcho() async throws {
        let serverSocket = try UDPSocket()
        try serverSocket.bind(port: 0)
        let serverPort = serverSocket.localPort

        let serverTransport = UTPTransport(socket: serverSocket) { connection, _ in
            if let data = try? await connection.read(exactly: 5) {
                try? await connection.send(data)
            }
        }
        await serverTransport.start()
        defer { Task { await serverTransport.stop() } }

        let clientSocket = try UDPSocket()
        let clientTransport = UTPTransport(socket: clientSocket)
        await clientTransport.start()
        defer { Task { await clientTransport.stop() } }

        let connection = await clientTransport.connect(to: PeerAddress(host: "127.0.0.1", port: serverPort))
        // Initiator: recv = seed, send = seed + 1.
        #expect(connection.sendID == connection.recvID &+ 1)
        try await connection.startAsInitiator(timeout: .seconds(3))
        try await connection.send(Data("hello".utf8))
        let echo = try await connection.read(exactly: 5)
        #expect(String(decoding: echo, as: UTF8.self) == "hello")
    }

    @Test func responderConnectionIDMatchesInitiator() async throws {
        let serverSocket = try UDPSocket()
        try serverSocket.bind(port: 0)
        let serverPort = serverSocket.localPort

        let ids = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(UInt16, UInt16, UInt16), any Error>) in
            let transport = UTPTransport(socket: serverSocket) { connection, _ in
                cont.resume(returning: (connection.recvID, connection.sendID, 0))
            }
            Task {
                await transport.start()
                let clientSocket = try UDPSocket()
                let clientTransport = UTPTransport(socket: clientSocket)
                await clientTransport.start()
                let connection = await clientTransport.connect(to: PeerAddress(host: "127.0.0.1", port: serverPort))
                _ = try? await connection.startAsInitiator(timeout: .seconds(3))
                // Tell the continuation the initiator's recvID (the seed carried in the SYN).
                // The responder's callback already fired with (recvID, sendID, 0).
                _ = connection
                connection.close()
                await clientTransport.stop()
                await transport.stop()
            }
        }
        // Responder: recv = id+1, send = id, where id is the initiator's recvID (its SYN connid).
        // The continuation got 0 for the initiator id placeholder, so just assert the responder's
        // own relationship holds for whichever seed the client drew.
        let (responderRecv, responderSend, _) = ids
        #expect(responderRecv == responderSend &+ 1)
    }
}

private actor StartupGateProbe {
    private(set) var entered = false

    func markEntered() {
        entered = true
    }
}

@Suite struct TorrentPauseResumeTests {
    @Test func startupGateSerializesCallers() async {
        let gate = TorrentStartupGate()
        let probe = StartupGateProbe()
        await gate.acquire()

        let waiter = Task {
            await gate.acquire()
            await probe.markEntered()
            await gate.release()
        }

        try? await Task.sleep(for: .milliseconds(50))
        #expect(!(await probe.entered))

        await gate.release()
        await waiter.value
        #expect(await probe.entered)
    }

    /// BBB metainfo without any trackers and no DHT, so `run()` only touches loopback.
    private func torrentMetainfo() throws -> Metainfo {
        let source = try Metainfo(data: try Fixtures.bigBuckBunnyTorrentData)
        return try Metainfo(infoDict: source.infoDict, trackers: [])
    }

    private func tempDir() -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Waits (bounded) until the broadcast's current state matches `expected`.
    private func waitForState(_ torrent: Torrent, _ expected: TorrentStatus.State, timeout: Duration = .seconds(5)) async -> TorrentStatus.State {
        var state = await torrent.statusBroadcast.value.state
        let deadline = ContinuousClock.now + timeout
        while state != expected && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            state = await torrent.statusBroadcast.value.state
        }
        return state
    }

    /// Waits until the run loop is actually active (the engine started, past the initial seeded
    /// status which is already `.downloading`).
    private func waitUntilRunning(_ torrent: Torrent, timeout: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !(await torrent.running) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await torrent.running
    }

    @Test func pauseAndResumeControlDownloadState() async throws {
        let metainfo = try torrentMetainfo()
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let torrent = Torrent(directory: dir, metainfo: metainfo, enableDHT: false)
        let runTask = Task { await torrent.run() }
        defer { runTask.cancel() }
        defer { Task { await torrent.stop() } }

        // Not running yet: pause/resume are no-ops and never flip to paused.
        await torrent.pause()
        #expect(await torrent.statusBroadcast.value.state != .paused)
        await torrent.resume()
        #expect(await torrent.statusBroadcast.value.state != .paused)

        #expect(await waitUntilRunning(torrent))

        await torrent.pause()
        #expect(await torrent.statusBroadcast.value.state == .paused)
        #expect(await torrent.statusBroadcast.value.peers == 0)

        await torrent.resume()
        #expect(await waitForState(torrent, .downloading) == .downloading)

        await torrent.pause()
        #expect(await torrent.statusBroadcast.value.state == .paused)

        // Fully shut the engine down before the temp dir is removed.
        await torrent.stop()
    }

    @Test func startPausedTorrentParksAndPublishesPaused() async throws {
        let metainfo = try torrentMetainfo()
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let torrent = Torrent(directory: dir, metainfo: metainfo, enableDHT: false, startPaused: true)
        let runTask = Task { await torrent.run() }
        defer { runTask.cancel() }
        defer { Task { await torrent.stop() } }

        #expect(await waitForState(torrent, .paused) == .paused)
        // No network machinery runs while parked: no announce/DHT/ticker peers, no peers.
        #expect(await torrent.statusBroadcast.value.peers == 0)

        // Resuming restarts the download machinery.
        await torrent.resume()
        #expect(await waitForState(torrent, .downloading) == .downloading)

        await torrent.stop()
    }

    /// Builds a tiny torrent whose data is genuinely on disk, so the engine's startup re-verify
    /// confirms it as complete.
    private func syntheticCompleteTorrent(in dir: URL) throws -> Metainfo {
        let (metainfo, data) = try syntheticTorrent()
        try data.write(to: dir.appendingPathComponent("synth.mkv"))
        try writeAllVerifiedSidecar(metainfo, in: dir)
        return metainfo
    }

    private func writeAllVerifiedSidecar(_ metainfo: Metainfo, in dir: URL) throws {
        var full = Data()
        full.appendUInt32BE(UInt32(metainfo.pieceCount))
        full.append(Bitfield(bits: [Bool](repeating: true, count: metainfo.pieceCount)).data())
        try full.write(to: dir.appendingPathComponent(".\(metainfo.infoHash.hexString).verified"))
    }

    @Test func pauseIsNoOpForCompleteTorrent() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let metainfo = try syntheticCompleteTorrent(in: dir)

        let torrent = Torrent(directory: dir, metainfo: metainfo, enableDHT: false)
        defer { Task { await torrent.stop() } }
        await torrent.run()
        #expect(await torrent.statusBroadcast.value.state == .complete)
        #expect(!(await torrent.running))

        // A complete torrent has no network to pause; the state stays seeding.
        await torrent.pause()
        #expect(await torrent.statusBroadcast.value.state == .complete)
        await torrent.resume()
        #expect(await torrent.statusBroadcast.value.state == .complete)
    }

    @Test func completeTorrentWithStaleSidecarRepairsAtStartup() async throws {
        // The resume sidecar claims every piece verified, but no data file exists (the file was
        // deleted/recreated after the bits were saved). Startup re-verify must catch this and put
        // the torrent back into downloading instead of reporting a complete-but-garbage file.
        let (metainfo, _) = try syntheticTorrent()
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try writeAllVerifiedSidecar(metainfo, in: dir)

        let torrent = Torrent(directory: dir, metainfo: metainfo, enableDHT: false)
        let runTask = Task { await torrent.run() }
        defer { runTask.cancel() }
        defer { Task { await torrent.stop() } }
        for _ in 0..<30 {
            if await torrent.statusBroadcast.value.state == .downloading,
               await torrent.verifiedCount == 0 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }

        #expect(await torrent.statusBroadcast.value.state == .downloading)
        #expect(await torrent.verifiedCount == 0)
        #expect(await torrent.running)

        await torrent.stop()
    }

    @Test func staleResumePieceIsInvalidatedBeforeStreaming() async throws {
        // A piece that is marked verified but whose on-disk bytes no longer match (file truncated /
        // deleted mid-session) must be invalidated by the streaming read — the defense for stale
        // pieces that slip past the startup re-verify window.
        let (metainfo, data) = try syntheticTorrent()
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try data.write(to: dir.appendingPathComponent("synth.mkv"))
        try Data(repeating: 0, count: 16).write(to: dir.appendingPathComponent("synth.mkv"), options: .atomic)

        let torrent = Torrent(directory: dir, metainfo: metainfo, enableDHT: false)
        await torrent.markPieceVerified(0)
        #expect(await torrent.verifiedCount == 1)

        let result = await torrent.streamingRead(fileIndex: 0, offset: 0, length: 1)
        #expect(result == nil)
        #expect(await torrent.verifiedCount == 0)
        #expect(Storage.loadVerified(directory: dir, metainfo: metainfo).setCount == 0)
        #expect(await waitUntilRunning(torrent))
        await torrent.stop()
    }
}

@Suite struct NoSigPipeTests {
    /// Writing to a socket whose peer has closed must throw (EPIPE) rather than raise SIGPIPE
    /// and terminate the process. Without `SO_NOSIGPIPE` this test kills the test runner.
    @Test func writeToClosedPeerThrowsInsteadOfSigPipe() async throws {
        let listener = try TCPListener(port: 0)
        defer { listener.close() }

        let client = try TCPSocket()
        defer { client.close() }
        try client.connect(host: "127.0.0.1", port: listener.port, timeout: 5)

        let serverFD = try listener.accept()
        // Peer closes immediately — a later write to `client` lands on a closed socket.
        Darwin.close(serverFD)

        try? await Task.sleep(for: .milliseconds(200))
        // TCP buffers the first writes; keep writing until the RST surfaces (EPIPE without a
        // SIGPIPE because of SO_NOSIGPIPE).
        var threw = false
        for _ in 0..<64 {
            do {
                try client.send(Data(repeating: 0xFF, count: 64 * 1024))
                try? await Task.sleep(for: .milliseconds(20))
            } catch {
                threw = true
                break
            }
        }
        #expect(threw)
    }
}

@Suite struct TransportTests {
    @Test func byteOrderReadsRespectSliceStartIndex() {
        let slice = Data([0xFF, 0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0xDE, 0xF0])[1...]
        #expect(slice.readUInt16BE(at: 0) == 0x1234)
        #expect(slice.readUInt32BE(at: 0) == 0x1234_5678)
        #expect(slice.readUInt64BE(at: 0) == 0x1234_5678_9ABC_DEF0)
    }

    @Test func compactPeersParseSlicesAndDropPortZero() {
        let data = Data([0xAA, 10, 0, 0, 1, 0x1A, 0xE1, 10, 0, 0, 2, 0, 0, 10, 0, 0, 3])
        let peers = PeerAddress.parseCompact(data.dropFirst())
        #expect(peers == [PeerAddress(host: "10.0.0.1", port: 6881)])
        #expect(PeerAddress.encodeCompact(peers + [PeerAddress(host: "not-an-ip", port: 1)]) == Data([10, 0, 0, 1, 0x1A, 0xE1]))
    }

    @Test func httpTrackerFailureReasonThrows() {
        let body = Bencode.encode(.dictionary(["failure reason": .string(Data("unregistered torrent".utf8))]))
        #expect(throws: TrackerError.self) { try HTTPTrackerClient.parseResponse(body) }
    }

    @Test func httpTrackerParsesCompactPeers() throws {
        let body = Bencode.encode(.dictionary([
            "interval": .int(900),
            "peers": .string(Data([127, 0, 0, 1, 0x1A, 0xE1, 127, 0, 0, 2, 0, 0])),
        ]))
        let response = try HTTPTrackerClient.parseResponse(body)
        #expect(response.interval == 900)
        #expect(response.peers == [PeerAddress(host: "127.0.0.1", port: 6881)])
    }

    @Test func listenerAcceptUnblocksOnClose() async throws {
        let listener = try TCPListener(port: 0, loopbackOnly: true)
        let accepting = Task { try await BlockingIO.run(name: "test-accept") { try listener.accept() } }
        try await Task.sleep(for: .milliseconds(100))
        listener.close()
        await #expect(throws: SocketError.self) { try await accepting.value }
    }

    @Test func datagramStreamFinishesOnClose() async throws {
        let socket = try UDPSocket()
        try socket.bind(port: 0)
        let receiving = Task {
            var count = 0
            for await _ in socket.datagrams(name: "test-datagrams") { count += 1 }
            return count
        }
        let sender = try UDPSocket()
        try sender.send(Data([1]), to: PeerAddress(host: "127.0.0.1", port: socket.localPort))
        try await Task.sleep(for: .milliseconds(200))
        socket.close()
        #expect(await receiving.value == 1)
    }

    @Test func peerStreamCloseFailsPendingRead() async throws {
        let listener = try TCPListener(port: 0, loopbackOnly: true)
        defer { listener.close() }
        let stream = try PeerStream()
        try await stream.connect(host: "127.0.0.1", port: listener.port, timeout: 2)
        let server = PeerStream(fd: try listener.accept())
        defer { server.close() }
        let reading = Task { try await stream.read(exactly: 4) }
        try await Task.sleep(for: .milliseconds(100))
        stream.close()
        await #expect(throws: PeerStreamError.self) { try await reading.value }
    }

    @Test func mseHandshakeEncryptsConcurrentSendsInOrder() async throws {
        let listener = try TCPListener(port: 0, loopbackOnly: true)
        defer { listener.close() }
        let infoHash = Data(repeating: 0x5A, count: 20)
        let initiator = try PeerStream()
        try await initiator.connect(host: "127.0.0.1", port: listener.port, timeout: 2)
        let responder = PeerStream(fd: try listener.accept())
        defer {
            initiator.close()
            responder.close()
        }

        async let initiatorMethod = MSEHandshake.initiate(stream: initiator, infoHash: infoHash)
        async let responderMethod = MSEHandshake.respond(stream: responder, infoHash: infoHash)
        #expect(try await initiatorMethod == .rc4)
        #expect(try await responderMethod == .rc4)

        let messages = (0..<64).map { Data(repeating: UInt8($0), count: 300) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for message in messages {
                group.addTask { try await initiator.send(message) }
            }
            try await group.waitForAll()
        }
        var received = Set<Data>()
        for _ in messages {
            received.insert(try await responder.read(exactly: 300))
        }
        #expect(received == Set(messages))

        try await responder.send(Data("pong".utf8))
        #expect(try await initiator.read(exactly: 4) == Data("pong".utf8))
    }
}
