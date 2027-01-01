import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox
import UIKit

/// 把 Annex-B 的 H.264 裸流封装成 CMSampleBuffer，交给 AVSampleBufferDisplayLayer 硬解显示。
final class H264Player {
    private let lock = NSLock()

    private var formatDescription: CMVideoFormatDescription?
    private var sps = Data()
    private var pps = Data()
    private var fps: Int32 = 30
    private var ptsValue: Int64 = 0
    private var waitingKeyframe = true
    private var hasLoggedFirstFrame = false

    private weak var displayLayer: AVSampleBufferDisplayLayer?

    var onLog: ((String) -> Void)?

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        lock.lock()
        displayLayer = layer
        lock.unlock()

        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        layer.preventsDisplaySleepDuringVideoPlayback = false
        layer.flush()
    }

    func detach() {
        lock.lock()
        displayLayer = nil
        lock.unlock()
    }

    func updateConfig(width: Int, height: Int, fps: Int) {
        lock.lock()
        if fps > 0 { self.fps = Int32(min(fps, 120)) }
        lock.unlock()
    }

    func setParameterSets(sps: Data, pps: Data) {
        let cleanSPS = Self.stripStartCode(sps)
        let cleanPPS = Self.stripStartCode(pps)
        guard cleanSPS.count > 3, cleanPPS.count > 2 else { return }

        var format: CMVideoFormatDescription?
        let status = cleanSPS.withUnsafeBytes { spsBuffer -> OSStatus in
            cleanPPS.withUnsafeBytes { ppsBuffer -> OSStatus in
                guard let spsBase = spsBuffer.bindMemory(to: UInt8.self).baseAddress,
                      let ppsBase = ppsBuffer.bindMemory(to: UInt8.self).baseAddress else {
                    return -1
                }
                let pointers: [UnsafePointer<UInt8>] = [spsBase, ppsBase]
                let sizes: [Int] = [cleanSPS.count, cleanPPS.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &format
                )
            }
        }

        guard status == noErr, let newFormat = format else {
            onLog?("SPS/PPS 解析失败 (\(status))")
            return
        }

        lock.lock()
        self.sps = cleanSPS
        self.pps = cleanPPS
        self.formatDescription = newFormat
        self.ptsValue = 0
        self.waitingKeyframe = true
        let dimensions = CMVideoFormatDescriptionGetDimensions(newFormat)
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let layer = self?.displayLayer else { return }
            layer.flush()
        }
        onLog?("解码器就绪 \(dimensions.width)x\(dimensions.height)")
    }

    func submit(frame: Data, isKeyframe: Bool) {
        lock.lock()
        guard let format = formatDescription else {
            lock.unlock()
            return
        }
        if waitingKeyframe && !isKeyframe {
            lock.unlock()
            return
        }
        waitingKeyframe = false
        let timescale = fps
        let pts = ptsValue
        ptsValue += 1
        lock.unlock()

        let nals = Self.nalUnits(from: frame)
        guard !nals.isEmpty else { return }

        var payload = Data()
        for nal in nals {
            guard nal.count < 16 * 1024 * 1024 else { continue }
            var length = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &length) { payload.append(contentsOf: $0) }
            payload.append(nal)
        }
        guard !payload.isEmpty else { return }

        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: payload.count,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: payload.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        ) == kCMBlockBufferNoErr, let block = blockBuffer else { return }

        // 内存块可能是懒分配的，先确保真的分配了，再把 AVCC 数据拷进去。
        guard CMBlockBufferAssureBlockMemory(block) == kCMBlockBufferNoErr else { return }

        let copyStatus = payload.withUnsafeBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base,
                                                 blockBuffer: block,
                                                 offsetIntoDestination: 0,
                                                 dataLength: payload.count)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: timescale),
            presentationTimeStamp: CMTime(value: pts, timescale: timescale),
            decodeTimeStamp: .invalid
        )
        var sampleSize = payload.count
        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr, let sample = sampleBuffer else { return }

        if !isKeyframe {
            CMSetAttachment(sample,
                            key: kCMSampleAttachmentKey_NotSync,
                            value: kCFBooleanTrue,
                            attachmentMode: kCMAttachmentMode_ShouldPropagate)
        }

        DispatchQueue.main.async { [weak self] in
            self?.enqueue(sample, isKeyframe: isKeyframe)
        }
    }

    func reset() {
        lock.lock()
        formatDescription = nil
        waitingKeyframe = true
        ptsValue = 0
        hasLoggedFirstFrame = false
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.displayLayer?.flush()
        }
    }

    private func enqueue(_ sample: CMSampleBuffer, isKeyframe: Bool) {
        guard let layer = displayLayer else { return }
        if layer.status == .failed {
            layer.flush()
        }
        if layer.requiresFlushToResumeDecoding {
            layer.flush()
        }
        if !hasLoggedFirstFrame {
            hasLoggedFirstFrame = true
            onLog?("开始渲染画面")
        }
        layer.enqueue(sample)
        if layer.status == .failed {
            layer.flush()
        }
    }

    // MARK: - NAL 处理

    /// 输入可能是 Annex-B（00 00 01 起始码）也可能是 AVCC（4 字节长度前缀），统一拆成裸 NAL。
    private static func nalUnits(from data: Data) -> [Data] {
        guard data.count > 4 else { return [] }
        let bytes = [UInt8](data)
        if startsWithStartCode(bytes) {
            return annexBNals(bytes)
        }
        return avccNals(bytes)
    }

    private static func startsWithStartCode(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 3 else { return false }
        if bytes[0] == 0, bytes[1] == 0, bytes[2] == 1 { return true }
        if bytes.count >= 4, bytes[0] == 0, bytes[1] == 0, bytes[2] == 0, bytes[3] == 1 { return true }
        return false
    }

    private static func annexBNals(_ bytes: [UInt8]) -> [Data] {
        var nals: [Data] = []
        var index = 0
        var start = -1
        while index + 2 < bytes.count {
            if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                if start >= 0, index > start {
                    nals.append(Data(bytes[start..<index]))
                }
                index += 3
                start = index
            } else {
                index += 1
            }
        }
        if start >= 0, start < bytes.count {
            nals.append(Data(bytes[start..<bytes.count]))
        }
        return nals.filter { !$0.isEmpty }
    }

    private static func avccNals(_ bytes: [UInt8]) -> [Data] {
        var nals: [Data] = []
        var index = 0
        while index + 4 <= bytes.count {
            let length = Int(bytes[index]) << 24
                | Int(bytes[index + 1]) << 16
                | Int(bytes[index + 2]) << 8
                | Int(bytes[index + 3])
            guard length > 0, index + 4 + length <= bytes.count else { break }
            nals.append(Data(bytes[(index + 4)..<(index + 4 + length)]))
            index += 4 + length
        }
        return nals
    }

    private static func stripStartCode(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        while startsWithStartCode(bytes) {
            if bytes.count >= 4, bytes[2] == 0 {
                bytes.removeFirst(4)
            } else {
                bytes.removeFirst(3)
            }
        }
        return Data(bytes)
    }
}
