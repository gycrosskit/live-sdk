// 完整编译 GycLiveClient 所需的关注接口。观看生命周期测试不允许触发关注请求。
public typealias V2TIMFail = (Int32, String?) -> Void
public struct V2TIMFollowOperationResult {
    public enum FollowType { case FOLLOW_TYPE_IN_BOTH_FOLLOWERS_LIST, FOLLOW_TYPE_IN_MY_FOLLOWING_LIST }
    public let followType: FollowType
    public let resultCode: Int32
    public let resultInfo: String?
    public let followersCount: Int64
}
public typealias FollowResult = ([V2TIMFollowOperationResult]?) -> Void
public final class V2TIMManager {
    public static func sharedInstance() -> V2TIMManager { fatalError("Unexpected IM request") }
    public func checkFollowType(userIDList: [String], succ: FollowResult, fail: V2TIMFail) {}
    public func followUser(userIDList: [String], succ: FollowResult, fail: V2TIMFail) {}
    public func unfollowUser(userIDList: [String], succ: FollowResult, fail: V2TIMFail) {}
    public func getUserFollowInfo(userIDList: [String], succ: FollowResult, fail: V2TIMFail) {}
}
