import Foundation

/// 等旧播放器的进房结束或超时，再提交离房并启动下一次进房。
/// 超时后只隔离本地旧代次；SDK 没有取消接口，无法确认厂商内部旧操作已经停止。
final class LiveAudienceRoomTransition {
    typealias Completion = () -> Void

    private enum Phase {
        case idle, joining(Int), joined(Int), leaving(Int)
    }

    private struct Join {
        let generation: Int
        let start: () -> Void
        let fail: (Int, String) -> Void
    }

    private let leave: @MainActor () -> Void
    private let joinTimeout: UInt64
    private var phase: Phase = .idle
    private var requested: Join?
    private var activeJoinFailure: ((Int, String) -> Void)?
    private var releaseCallbacks: [Completion] = []
    private var timeout: Task<Void, Never>?

    init(
        joinTimeout: UInt64 = 20_000_000_000,
        leave: @escaping @MainActor () -> Void
    ) {
        self.joinTimeout = joinTimeout
        self.leave = leave
    }

    @MainActor
    func owns(_ generation: Int) -> Bool {
        switch phase {
        case .joining(let owner), .joined(let owner), .leaving(let owner):
            return owner == generation
        case .idle:
            return false
        }
    }

    @MainActor
    func isJoined(_ generation: Int) -> Bool {
        guard case .joined(let owner) = phase else { return false }
        return owner == generation
    }

    @MainActor
    func join(generation: Int, start: @escaping () -> Void, fail: @escaping (Int, String) -> Void) {
        requested = Join(generation: generation, start: start, fail: fail)
        switch phase {
        case .idle: startRequestedJoin()
        case .joined(let owner): startLeave(owner)
        case .joining, .leaving: break
        }
    }

    /// 即使原页面已释放，旧 join 的回执也必须推进共享 Store 的清理。
    @MainActor
    func finishJoin(_ generation: Int) -> Bool {
        guard case .joining(let owner) = phase, owner == generation else { return false }
        let keepJoin = activeJoinFailure != nil && requested == nil
        activeJoinFailure = nil
        if keepJoin {
            clearTimeout()
            phase = .joined(generation)
            return true
        }
        startLeave(generation)
        return false
    }

    @MainActor
    func release(_ completion: Completion? = nil) {
        requested = nil
        activeJoinFailure = nil
        waitForRelease(completion)
        switch phase {
        case .joined(let owner): startLeave(owner)
        case .idle, .joining, .leaving: break
        }
    }

    /// 重复释放旧 View 只等待原清理，不能撤销新 View 的进房请求。
    @MainActor
    func waitForRelease(_ completion: Completion?) {
        guard let completion else { return }
        if case .idle = phase {
            completion()
        } else {
            releaseCallbacks.append(completion)
        }
    }

    /// 已确认注销的腾讯运行时不会继续占用旧会话，迟到回执不能改变新状态。
    @MainActor
    func resetAfterLogout() {
        let callbacks = releaseCallbacks
        releaseCallbacks.removeAll()
        requested = nil
        activeJoinFailure = nil
        phase = .idle
        clearTimeout()
        callbacks.forEach { $0() }
    }

    @MainActor
    private func startRequestedJoin() {
        guard case .idle = phase, let requested else { return }
        self.requested = nil
        activeJoinFailure = requested.fail
        let generation = requested.generation
        phase = .joining(generation)
        timeout = Task { [weak self, delay = joinTimeout] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard let self, case .joining(let owner) = self.phase, owner == generation else { return }
            let fail = self.activeJoinFailure
            self.activeJoinFailure = nil
            // join 已过期限才尝试一次离房；迟到 join 回执不能释放新播放器。
            self.startLeave(owner)
            fail?(-20_002, "Tencent live join timed out")
        }
        requested.start()
    }

    @MainActor
    private func startLeave(_ generation: Int) {
        phase = .leaving(generation)
        clearTimeout()
        // leaveChannel 没有回执。必须等 stopPlay 和 leaveChannel 都返回，才交还本地所有权。
        leave()
        guard case .leaving(let owner) = phase, owner == generation else { return }
        let callbacks = releaseCallbacks
        releaseCallbacks.removeAll()
        phase = .idle
        callbacks.forEach { $0() }
        startRequestedJoin()
    }

    @MainActor
    private func clearTimeout() {
        timeout?.cancel()
        timeout = nil
    }
}
