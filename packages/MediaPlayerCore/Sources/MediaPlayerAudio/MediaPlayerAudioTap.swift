import Foundation

public protocol MediaPlayerAudioTap: AnyObject {
    var tapIsActive: Bool { get }
    var tapActivation: Int { get }
    func feedAudioTap(_ data: Data, sampleIndex: Int64, restart: Bool)
}
