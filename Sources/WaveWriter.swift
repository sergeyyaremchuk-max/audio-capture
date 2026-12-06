import AudioToolbox
import Foundation
import Accelerate

struct Reading {
    var frames: UInt64 = 0
    var peak: Float = 0
    var hadSignal = false
    var status: OSStatus = noErr
}

// Access only on the serial I/O queue while the device is running.
final class WaveWriter {
    let format: AudioStreamBasicDescription
    let url: URL
    private var file: ExtAudioFileRef?
    private(set) var reading = Reading()
    var paused = false {
        didSet { reading.peak = 0 }
    }

    init(url: URL, format: AudioStreamBasicDescription) throws {
        self.url = url
        self.format = format
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        guard format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              format.mChannelsPerFrame == 2, format.mBytesPerFrame == (planar ? 4 : 8),
              format.mSampleRate.isFinite, format.mSampleRate > 0 else {
            throw CaptureError("Устройство вернуло неподдерживаемый формат. Выберите стереовыход и попробуйте снова.")
        }

        // Integer PCM WAV plays in standard Mac players and local MP3 encoders.
        var disk = AudioStreamBasicDescription(mSampleRate: format.mSampleRate,
            mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2,
            mBitsPerChannel: 16, mReserved: 0)
        try check(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileWAVEType, &disk, nil, 0, &file),
                  "Не удалось создать WAV в выбранной папке")
        guard let file else { throw CaptureError("Не удалось открыть WAV.") }
        do {
            var client = format
            try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                      UInt32(MemoryLayout.size(ofValue: client)), &client), "Формат записи недоступен")
            try check(ExtAudioFileWriteAsync(file, 0, nil), "Не удалось подготовить запись")
        } catch {
            _ = close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func consume(_ input: UnsafePointer<AudioBufferList>) {
        guard !paused, reading.status == noErr, let file else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, first.mDataByteSize > 0 else { return }
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let expectedBuffers = planar ? 2 : 1
        let frames = first.mDataByteSize / format.mBytesPerFrame
        guard buffers.count == expectedBuffers, frames > 0,
              first.mDataByteSize % format.mBytesPerFrame == 0 else {
            reading.status = kAudio_ParamError
            return
        }
        // Leave space for the RIFF header before its 32-bit size field overflows.
        guard reading.frames + UInt64(frames) < (UInt64(UInt32.max) - 65536) / 4 else {
            reading.status = kAudioFilePositionError
            return
        }
        var peak: Float = 0
        for buffer in buffers {
            guard let data = buffer.mData, buffer.mNumberChannels == (planar ? 1 : 2),
                  buffer.mDataByteSize == first.mDataByteSize else {
                reading.status = kAudio_ParamError
                return
            }
            var bufferPeak: Float = 0
            vDSP_maxmgv(data.assumingMemoryBound(to: Float.self), 1, &bufferPeak,
                        vDSP_Length(buffer.mDataByteSize / 4))
            peak = max(peak, bufferPeak)
        }
        reading.status = ExtAudioFileWriteAsync(file, frames, input)
        if reading.status == noErr {
            reading.frames += UInt64(frames)
            reading.peak = max(reading.peak, peak)
            if peak > 0.00001 { reading.hadSignal = true }
        }
    }

    func poll() -> Reading {
        let value = reading
        reading.peak = 0
        return value
    }

    @discardableResult func close() -> OSStatus {
        guard let file else { return noErr }
        self.file = nil
        return ExtAudioFileDispose(file)
    }
    deinit { close() }
}
