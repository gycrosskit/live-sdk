import Foundation

/// LiveListStore 不接收会话令牌，也无法取消。超时仅通知失败，旧操作结算前不能复用共享房间。
final class LiveAudienceRoomTransition {
    typealias Completion = (Int?, String?) -> Void

    private enum Phase {
        case idle, joining(Int), joined(Int), leaving(Int)
    }

    private struct Join {
        let generation: Int
        let sharedStore: Bool
        let start: () -> Void
        let fail: (Int, String) -> Void
    }

    private let leave: @MainActor (@escaping Completion) -> Void
    private let joinTimeout: UInt64
    private var phase: Phase = .idle
    private var requested: Join?
    private var activeJoinFailure: ((Int, String) -> Void)?
    private var releaseCallbacks: [Completion] = []
    private var timeout: Task<Void, Never>?

    init(
        joinTimeout: UInt64 = 20_000_000_000,
        leave: @escaping @MainActor (@escaping Completion) -> Void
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
    func isPending(_ generation: Int) -> Bool {
        if requested?.generation == generation { return true }
        guard case .joining(let owner) = phase else { return false }
        return owner == generation && activeJoinFailure != nil
    }

    @MainActor
    func isJoined(_ generation: Int) -> Bool {
        guard case .joined(let owner) = phase else { return false }
        return owner == generation
    }

    @MainActor
    func join(generation: Int, sharedStore: Bool = false, start: @escaping () -> Void, fail: @escaping (Int, String) -> Void) {
        requested = Join(generation: generation, sharedStore: sharedStore, start: start, fail: fail)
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
        clearTimeout()
        if keepJoin {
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
            completion(nil, nil)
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
        callbacks.forEach { $0(nil, nil) }
    }

    @MainActor
    private func startRequestedJoin() {
        guard case .idle = phase, let requested else { return }
        self.requested = nil
        activeJoinFailure = requested.fail
        let generation = requested.generation
        phase = .joining(generation)
        armTimeout(joinTimeout) { [weak self, sharedStore = requested.sharedStore] in
            guard let self, case .joining(let owner) = self.phase,
                  owner == generation else { return }
            let fail = self.activeJoinFailure
            self.activeJoinFailure = nil
            // 独立播放器可直接离频道。共享进房即使超时，也要由 finishJoin 在回执后发起离房。
            if !sharedStore { self.startLeave(owner) }
            fail?(-20_002, "Tencent live join timed out")
        }
        requested.start()
    }

    @MainActor
    private func startLeave(_ generation: Int) {
        if case .leaving = phase { return }
        phase = .leaving(generation)
        // KMP 负责离房超时告警。只有实际回执或已确认的注销才能交付 release。
        leave { [weak self] code, message in
            LiveMainThread.run {
                self?.finishLeave(generation, code: code, message: message)
            }
        }
    }

    @MainActor
    private func finishLeave(_ generation: Int, code: Int?, message: String?) {
        guard case .leaving(let owner) = phase, owner == generation else { return }
        clearTimeout()
        let callbacks = releaseCallbacks
        releaseCallbacks.removeAll()
        // 退房错误只交给旧会话；它不能成为新会话的进房错误或永久屏障。
        phase = .idle
        callbacks.forEach { $0(code, message) }
        startRequestedJoin()
    }

    @MainActor
    private func armTimeout(_ delay: UInt64, onTimeout: @escaping @MainActor () -> Void) {
        clearTimeout()
        timeout = Task {
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard !Task.isCancelled else { return }
            onTimeout()
        }
    }

    @MainActor
    private func clearTimeout() {
        timeout?.cancel()
        timeout = nil
    }
}
