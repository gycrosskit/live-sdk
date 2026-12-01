import AtomicXCore
import UIKit

/** AtomicXCore 系统 PiP 接线；前台应用内小窗仍由 `AudiencePresentationBridge` 管理。 */
extension GycLiveClient {
    /// 返回值只代表请求已提交；系统实际状态由宿主 PiP 生命周期回调同步，实验接口回执不改变观看快照。
    /// - Parameter wideContent: true 使用横向画布，false 使用竖向画布。
    public func enterPictureInPicture(wideContent: Bool) -> Bool {
        onMainSync { [self] in
            guard let liveID = activeLiveID,
                  activeAudienceView?.window != nil else {
                log(.warning, "iOS 画中画请求被拒绝：观看会话或播放 View 尚未就绪")
                return false
            }
            return configurePictureInPicture(
                enabled: true,
                liveID: liveID,
                wideContent: wideContent,
                notify: true
            )
        }
    }

    /// 后台准备由 UIKit 容器接收结果，避免把准备阶段误报为 shared 已进入系统 PiP。
    /// - Parameter wideContent: true 使用横向画布，false 使用竖向画布。
    /// - Parameter completion: Main 回报实验接口成功标记，不能证明系统浮窗可见。
    public func enableBackgroundPictureInPicture(
        wideContent: Bool,
        completion: @escaping (Bool) -> Void
    ) -> Bool {
        onMainSync { [self] in
            guard let liveID = activeLiveID,
                  activeAudienceView?.window != nil else {
                completion(false)
                return false
            }
            return configurePictureInPicture(
                enabled: true,
                liveID: liveID,
                wideContent: wideContent,
                notify: false,
                completion: completion
            )
        }
    }

    /// Main 关闭本组件提交的系统 PiP，退出观看前须清理。
    public func disableBackgroundPictureInPicture() {
        onMain { [weak self] in
            self?.releasePictureInPicture(notify: false)
        }
    }

    /** 关闭 SDK 管理的系统 PiP；退出直播时必须先关闭，避免 SDK 残留后台播放状态。 */
    @MainActor
    func releasePictureInPicture(notify: Bool) {
        guard pictureInPictureEnabled, let liveID = activeLiveID else {
            if notify { audienceObserver?.onPictureInPictureChanged(enabled: false) }
            return
        }
        _ = configurePictureInPicture(
            enabled: false,
            liveID: liveID,
            wideContent: false,
            notify: notify
        )
    }

    /** 通过 AtomicXCore 直播 Store 提交带 `room_id` 的请求，保留当前观看会话。 */
    @MainActor
    private func configurePictureInPicture(
        enabled: Bool,
        liveID: String,
        wideContent: Bool,
        notify: Bool,
        completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        let width = wideContent ? 1280 : 720
        let height = wideContent ? 720 : 1280
        let jsonObject: [String: Any] = [
            "api": "enablePictureInPicture",
            "params": [
                "enable": enabled,
                "room_id": liveID,
                "canvas": [
                    "width": width,
                    "height": height,
                    "backgroundColor": "#0f1014",
                ],
                "regions": [[
                    "userId": "",
                    "userName": "",
                    "backgroundColor": "",
                    "width": 1.0,
                    "height": 1.0,
                    "x": 0.0,
                    "y": 0.0,
                    "fillMode": 1,
                    "streamType": "high",
                    "backgroundImage": "",
                ]],
            ],
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: jsonObject),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            log(.error, "iOS 画中画参数序列化失败")
            if notify { audienceObserver?.onPictureInPictureChanged(enabled: false) }
            completion?(false)
            return false
        }

        pictureInPictureRequestSerial += 1
        let requestSerial = pictureInPictureRequestSerial
        let generation = audienceGeneration
        pictureInPictureEnabled = enabled
        LiveListStore.shared.callExperimentalAPI(jsonStr: jsonString) { [weak self] code, _, response in
            self?.onMain {
                guard let self, requestSerial == self.pictureInPictureRequestSerial,
                      generation == self.audienceGeneration, self.activeLiveID == liveID else { return }
                let success = code == 0 && self.isPictureInPictureResponseSuccessful(response)
                self.pictureInPictureEnabled = enabled && success
                let message = "iOS AtomicXCore 画中画响应，code=\(code), enable=\(enabled), success=\(success)"
                if success {
                    self.log(.info, message)
                } else {
                    self.log(.warning, message)
                }
                // SDK 的 enable 回执只是准备成功，不能据此报告系统浮窗已可见。
                // 会话关闭时清理 false；启动/停止的真实状态由宿主 updatePictureInPicture 同步。
                if notify && !enabled {
                    self.audienceObserver?.onPictureInPictureChanged(enabled: false)
                }
                completion?(enabled && success)
            }
        }
        return true
    }

    /** 只把明确错误判为失败，兼容 SDK 不带响应正文的情况。 */
    private func isPictureInPictureResponseSuccessful(_ response: String) -> Bool {
        let normalized = response.lowercased()
        if normalized.contains("illegal api") ||
            normalized.contains("error") ||
            normalized.contains("fail") {
            return false
        }
        guard let data = response.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return true
        }
        if let code = object["code"] as? NSNumber { return code.intValue == 0 }
        if let result = object["result"] as? NSNumber { return result.intValue == 0 }
        return true
    }
}
