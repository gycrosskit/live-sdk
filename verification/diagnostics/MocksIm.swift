import Foundation

public protocol V2TIMGroupListener: AnyObject {
    func onReceiveRESTCustomData(groupID: String?, data: Data?)
    func onMemberKicked(groupID: String?, opUser: V2TIMGroupMemberInfo, memberList: [V2TIMGroupMemberInfo])
    func onGroupDismissed(groupID: String?, opUser: V2TIMGroupMemberInfo)
}
public protocol V2TIMSDKListener: AnyObject {
    func onConnecting()
    func onConnectSuccess()
    func onConnectFailed(_ code: Int32, err: String?)
    func onKickedOffline()
    func onUserSigExpired()
}
public final class V2TIMGroupMemberInfo { public var userID: String? = "" }
public final class V2TIMManager {
    public static let shared = V2TIMManager()
    public var accounts: [V2TIMSDKListener] = []
    public var groups: [V2TIMGroupListener] = []
    public static func sharedInstance() -> V2TIMManager? { shared }
    public func addGroupListener(listener: V2TIMGroupListener) { groups.append(listener) }
    public func removeGroupListener(listener: V2TIMGroupListener) { groups.removeAll { $0 === listener } }
    public func addIMSDKListener(listener: V2TIMSDKListener) { accounts.append(listener) }
    public func removeIMSDKListener(listener: V2TIMSDKListener) { accounts.removeAll { $0 === listener } }
}
