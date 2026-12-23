import SwiftUI
import Combine

/// View-local state with the same call-site shape as SwiftUI's `@State`.
///
/// Why this exists: from the macOS 27 SDK, `@State` is implemented as a compiler
/// macro whose plugin ships with Xcode but not with the standalone Command Line
/// Tools. ClipVault must build with either toolchain (see BUILD.md), so views use
/// this wrapper, which is built only on `@StateObject` and `ObservableObject`.
@propertyWrapper
struct LocalState<Value>: DynamicProperty {
    final class Storage: ObservableObject {
        @Published var value: Value
        init(_ value: Value) { self.value = value }
    }

    @StateObject private var storage: Storage

    init(wrappedValue: @autoclosure @escaping () -> Value) {
        _storage = StateObject(wrappedValue: Storage(wrappedValue()))
    }

    var wrappedValue: Value {
        get { storage.value }
        nonmutating set { storage.value = newValue }
    }

    var projectedValue: Binding<Value> {
        Binding(get: { storage.value }, set: { storage.value = $0 })
    }
}
