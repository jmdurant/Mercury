//
//  RecordingViewModel.swift
//  Mercury Watch App
//
//  Created by Marco Tammaro on 27/06/24.
//

import Foundation
import SwiftUI
import AVFoundation

@Observable
class RecorderService {
    
    static let updateInterval: Double = 0.01
    var waveformSamples: [Float] = []
    var elapsedTime: TimeInterval = .zero
    
    private var audioRecorder: AVAudioRecorder?
    private var recFilePath: URL
    private let logger = LoggerService(RecorderService.self)
    var waveformTimer: Timer?
    
    init(recFilePath: URL) {
        self.recFilePath = recFilePath
    }
    
    deinit {
        waveformTimer?.invalidate()
        audioRecorder?.stop()
        audioRecorder = nil
    }
    
    func initAudioRecorder() {
        do {
            
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, mode: .default)
            try audioSession.setActive(true)
            
            let recSettings = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 48000,
                AVEncoderBitRateKey: 256000,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.max.rawValue
            ]
            
            audioRecorder = try AVAudioRecorder(url: recFilePath, settings: recSettings)
            audioRecorder?.isMeteringEnabled = true
            audioRecorder?.prepareToRecord()
            
        } catch {
            logger.log(error, level: .error)
            return
        }
    }
    
    func updateWaveform() {
        
        guard audioRecorder?.isRecording ?? false
        else { return }
        
        audioRecorder?.updateMeters()
        
        // Gives -160...0 values
        guard let decibel = audioRecorder?.averagePower(forChannel: 0)
        else { return }
        
        // Normalization parameters
        typealias MinMax = (min: Float, max: Float)
        let normalizationFrom: MinMax = (-60, -20)
        let normalizationTo: MinMax = (1.0, 0.1)
        
        // Calculate the normalized value
        let normalizedValue = (decibel - normalizationFrom.min) / (normalizationFrom.max - normalizationFrom.min)
        
        // Scale the normalized value to the end range
        let scaledNormalizedValue = (normalizedValue * (normalizationTo.max - normalizationTo.min)) + normalizationTo.min
        
        self.waveformSamples.append(scaledNormalizedValue)
        self.elapsedTime = audioRecorder?.currentTime ?? elapsedTime
        
    }
    
    func startRecordingAudio() -> Bool {
        guard audioRecorder?.record() == true else { return false }
        waveformTimer = Timer.scheduledTimer(withTimeInterval: Self.updateInterval, repeats: true) { [weak self] _ in
            self?.updateWaveform()
        }
        return true
    }

    func stopRecordingAudio() {
        if let audioRecorder, audioRecorder.isRecording {
            elapsedTime = audioRecorder.currentTime
        }
        audioRecorder?.stop()
        waveformTimer?.invalidate()
    }

    func clearWaveform() {
        waveformSamples = []
    }
}
