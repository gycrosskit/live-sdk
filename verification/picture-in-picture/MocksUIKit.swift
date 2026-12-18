@_exported import CoreGraphics
@_exported import Foundation
open class UIView {
    public enum Color { case black }
    public enum Mask { case flexibleWidth, flexibleHeight }
    public var backgroundColor: Color?
    public var isUserInteractionEnabled = true
    public var clipsToBounds = false
    public var window: UIView?
    public var frame = CGRect()
    public var bounds = CGRect()
    public var autoresizingMask: [Mask] = []
    public private(set) var subviews: [UIView] = []
    public private(set) weak var superview: UIView?
    public func addSubview(_ child: UIView) { subviews.append(child); child.superview = self }
    public func removeFromSuperview() { superview?.subviews.removeAll { $0 === self }; superview = nil }
    @MainActor open func layoutSubviews() {}
    @MainActor open func didMoveToWindow() {}
    public init() {}
}
