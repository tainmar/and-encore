// Makes a Live Photo of a video, for the simulator's library, which comes without any:
//     swift make-live-photo.swift library/live.mp4 <folder>
// That gives live.jpg and live.mov. Photos takes them for one when both carry the same identifier, and the film
// says at which moment the photo was taken.
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

let video = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let folder = URL(fileURLWithPath: CommandLine.arguments[2])
let identifier = UUID().uuidString
let taken = CMTime(seconds: 1.5, preferredTimescale: 600)

// The photo
let generator = AVAssetImageGenerator(asset: video)
let picture = try await generator.image(at: taken).image
let photo = CGImageDestinationCreateWithURL(folder.appendingPathComponent("live.jpg") as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(photo, picture, [
    kCGImagePropertyMakerAppleDictionary: ["17": identifier],
    kCGImagePropertyExifDictionary: [
        kCGImagePropertyExifDateTimeOriginal: "2026:06:03 10:00:00",
        kCGImagePropertyExifOffsetTimeOriginal: "+00:00",
    ],
] as CFDictionary)
guard CGImageDestinationFinalize(photo) else { fatalError("no photo") }

// The film
func item(_ key: String, _ value: NSObject & NSCopying, _ type: CFString) -> AVMetadataItem {
    let item = AVMutableMetadataItem()
    item.keySpace = .quickTimeMetadata
    item.key = key as NSString
    item.value = value
    item.dataType = type as String
    return item
}

let film = folder.appendingPathComponent("live.mov")
try? FileManager.default.removeItem(at: film)
let writer = try AVAssetWriter(outputURL: film, fileType: .mov)
writer.metadata = [
    item("com.apple.quicktime.content.identifier", identifier as NSString, kCMMetadataBaseDataType_UTF8),
    item("com.apple.quicktime.creationdate", "2026-06-03T10:00:00+0000" as NSString, kCMMetadataBaseDataType_UTF8),
]
let track = try await video.loadTracks(withMediaType: .video)[0]
let reader = try AVAssetReader(asset: video)
let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
reader.add(output)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: try await track.load(.formatDescriptions)[0])
writer.add(input)

let stillTime = "com.apple.quicktime.still-image-time"
var description: CMFormatDescription?
CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
    allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
    metadataSpecifications: [[
        kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: "mdta/\(stillTime)",
        kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_SInt8,
    ]] as CFArray,
    formatDescriptionOut: &description
)
let moments = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: moments)
writer.add(moments)

guard reader.startReading(), writer.startWriting() else { fatalError("\(String(describing: reader.error ?? writer.error))") }
writer.startSession(atSourceTime: .zero)
adaptor.append(AVTimedMetadataGroup(
    items: [item(stillTime, 0 as NSNumber, kCMMetadataBaseDataType_SInt8)],
    timeRange: CMTimeRange(start: taken, duration: CMTime(value: 20, timescale: 600))
))
moments.markAsFinished()
while let sample = output.copyNextSampleBuffer() {
    while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
    input.append(sample)
}
input.markAsFinished()
await writer.finishWriting()
guard writer.status == .completed else { fatalError("\(String(describing: writer.error))") }
