enum DefaultOverride<Value: Hashable>: Hashable {
    case appDefault
    case none
    case value(Value)

    init(isOverridden: Bool, value: Value?) {
        self = isOverridden ? value.map(Self.value) ?? .none : .appDefault
    }

    var storedValue: Value? {
        if case .value(let value) = self { value } else { nil }
    }
}
