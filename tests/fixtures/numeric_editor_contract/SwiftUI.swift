// Compile-only Linux/macOS stand-in. The real TrainerNumberField source is compiled unchanged.
public protocol View {}
public struct EmptyView: View { public init() {} }
public protocol ObservableObject: AnyObject {}
public typealias CGFloat = Double
public enum TextAlignment { case leading, center, trailing }

@propertyWrapper public struct Binding<Value> {
    public var wrappedValue: Value
    public var projectedValue: Self { self }
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

@propertyWrapper public struct EnvironmentObject<Value: ObservableObject> {
    public init() {}
    public var wrappedValue: Value { fatalError("compile-only fixture") }
}

extension View {
    public func frame(width: CGFloat) -> Self { self }
    public func disabled(_ value: Bool) -> Self { self }
}
