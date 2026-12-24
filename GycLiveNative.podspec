Pod::Spec.new do |s|
  s.name = 'GycLiveNative'
  s.version = '2.1.3'
  s.summary = '腾讯 AtomicX iOS 原生直播观看、IM 与系统 PiP 适配'
  s.homepage = 'https://github.com/gycrosskit/live-sdk'
  s.license = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.author = 'GY CrossKit'
  s.source = { :git => 'https://github.com/gycrosskit/live-sdk.git', :tag => "native-#{s.version}" }
  s.ios.deployment_target = '15.0'
  s.swift_version = '5.9'
  s.static_framework = true
  s.default_subspecs = 'Core'
  s.frameworks = 'UIKit', 'Foundation'
  s.subspec 'Core' do |core|
    core.source_files = 'ios/Sources/GycLiveNative/*.swift'
    core.frameworks = 'Combine'
    # 宿主 Swift 桥随所消费的 Core 启用播放模式，旧版和仅 Renderer 的宿主保持原协议。
    core.user_target_xcconfig = { 'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => '$(inherited) GYC_LIVE_PLAYBACK_MODE' }
    core.dependency 'AtomicXCore', '5.4.1'
    core.dependency 'TXIMSDK_Plus_iOS_XCFramework', '9.1.7834'
    core.dependency 'TXLiteAVSDK_Professional', '13.6.21648'
  end
  s.subspec 'Renderer' do |renderer|
    renderer.source_files = 'ios/Sources/GycLiveRenderer/*.swift'
    renderer.dependency 'OpenKuiklyIOSRender', '>= 2.29.1', '< 3.0'
  end
end
