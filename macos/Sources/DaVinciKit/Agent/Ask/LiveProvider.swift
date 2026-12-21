import Foundation

/// A realtime brain that hears audio and sees frames while the person is
/// still talking. P20.6 owns the implementations.
public protocol LiveProvider: BrainProvider {
    func appendAudio(_ pcm: Data) async
    func appendFrame(_ frame: Frame) async
}
