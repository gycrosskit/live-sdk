import UIKit

public enum TRTCVideoStreamType { case big, small, sub }
public enum TXLiteAVError: Int { case media = -1 }
public struct TRTCRemoteStatistics {
    public let userId: String
    public let streamType: TRTCVideoStreamType
    public let frameRate: UInt32
    public init(_ user: String, _ type: TRTCVideoStreamType, _ fps: UInt32) {
        userId = user; streamType = type; frameRate = fps
    }
}
public struct TRTCStatistics {
    public let remoteStatistics: [TRTCRemoteStatistics]?
    public init(_ samples: [TRTCRemoteStatistics]) { remoteStatistics = samples }
}
public protocol TRTCCloudDelegate: AnyObject {
    func onUserVideoAvailable(_ userId: String, available: Bool)
    func onUserAudioAvailable(_ userId: String, available: Bool)
    func onFirstVideoFrame(_ userId: String, streamType: TRTCVideoStreamType, width: Int32, height: Int32)
    func onStatistics(_ statistics: TRTCStatistics)
    func onError(_ errCode: TXLiteAVError, errMsg: String?, extInfo: [AnyHashable: Any]?)
}
public final class TRTCCloud {
    private static let shared = TRTCCloud()
    public static func sharedInstance() -> TRTCCloud { shared }
    public weak var delegate: TRTCCloudDelegate?
    public var operations: [String] = []
    public var audioEnabled: (() -> Void)?
    public func addDelegate(_ delegate: TRTCCloudDelegate) {
        precondition(self.delegate == nil)
        self.delegate = delegate
    }
    public func removeDelegate(_ delegate: TRTCCloudDelegate) {
        precondition(self.delegate === delegate)
        self.delegate = nil
    }
    public func setDefaultStreamRecvMode(_ audio: Bool, video: Bool) {
        operations.append("mode \(audio) \(video)")
    }
    public func startRemoteView(_ user: String, streamType: TRTCVideoStreamType, view: UIView) {
        precondition(streamType == .big)
        operations.append("start \(user)")
    }
    public func stopRemoteView(_ user: String, streamType: TRTCVideoStreamType) {
        operations.append("stop \(user)")
    }
    public func muteRemoteAudio(_ user: String, mute: Bool) {
        operations.append("mute \(user) \(mute)")
        if !mute { audioEnabled?() }
    }
}
