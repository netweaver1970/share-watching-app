// SPDX-License-Identifier: Apache-2.0
// Bindings to one element of a list, found by id rather than by position. SwiftUI may read a
// row's binding once more after the element behind it was removed; a binding by position
// (`$list[i]`, `ForEach($list)`) then reads past the end and the app stops. These read the
// fallback instead, and a write to an element that is gone does nothing.
import SwiftUI

extension Binding {
    func element<E: Identifiable>(_ id: E.ID, fallback: E) -> Binding<E> where Value == [E] {
        Binding<E>(get: { wrappedValue.first { $0.id == id } ?? fallback },
                   set: { v in if let i = wrappedValue.firstIndex(where: { $0.id == id }) { wrappedValue[i] = v } })
    }
}
