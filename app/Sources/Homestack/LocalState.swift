import Combine
import SwiftUI

/// A drop-in for SwiftUI's `@State` that doesn't need the SwiftUIMacros plugin.
///
/// Newer macOS SDKs implement `@State` as a macro, and the macro plugin only ships with
/// full Xcode. Using this wrapper lets Homestack build with just the free Command Line
/// Tools (`xcode-select --install`), no 10 GB Xcode download needed.
@propertyWrapper
struct LocalState<Value>: DynamicProperty {
    @StateObject private var box: LocalStateBox<Value>

    init(wrappedValue: Value) {
        _box = StateObject(wrappedValue: LocalStateBox(wrappedValue))
    }

    init() where Value: ExpressibleByNilLiteral {
        self.init(wrappedValue: nil)
    }

    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.value = newValue }
    }

    var projectedValue: Binding<Value> { $box.value }
}

final class LocalStateBox<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}
