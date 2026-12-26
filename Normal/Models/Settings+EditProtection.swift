import Foundation

extension Settings {
    var editProtectionMode: EditProtectionMode {
        get {
            guard let rawValue = editProtectionRawValue else { return .unblockAll }
            return EditProtectionMode(rawValue: rawValue) ?? .requireKey
        }
        set {
            editProtectionRawValue = newValue.rawValue
        }
    }

    var editDurationOverride: DefaultOverride<TimedUnblockDuration> {
        get {
            DefaultOverride(
                isOverridden: overridesEditDefaultDuration,
                value: editDefaultUnblockSeconds.flatMap(TimedUnblockDuration.init(validating:))
            )
        }
        set {
            overridesEditDefaultDuration = newValue != .appDefault
            editDefaultUnblockSeconds = newValue.storedValue?.seconds
        }
    }

    var editKeyOverride: DefaultOverride<KeyType> {
        get {
            DefaultOverride(isOverridden: overridesEditDefaultKey, value: editDefaultKeyType)
        }
        set {
            overridesEditDefaultKey = newValue != .appDefault
            editDefaultKeyType = newValue.storedValue
        }
    }

    var resolvedEditDefaultDuration: TimedUnblockDuration? {
        resolvedDuration(for: editDurationOverride)
    }

    var resolvedEditDefaultKeyType: KeyType? {
        resolvedKeyType(for: editKeyOverride)
    }
}
