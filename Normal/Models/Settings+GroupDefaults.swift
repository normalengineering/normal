extension Settings {
    func resolvedDuration(for override: DefaultOverride<TimedUnblockDuration>) -> TimedUnblockDuration? {
        switch override {
        case .appDefault: defaultDuration
        case .none: nil
        case .value(let duration): unblockDurations.contains(duration) ? duration : nil
        }
    }

    func resolvedKeyType(for override: DefaultOverride<KeyType>) -> KeyType? {
        switch override {
        case .appDefault: defaultKeyType
        case .none: nil
        case .value(let keyType): keyType
        }
    }

    func defaultDuration(for group: AppGroup?) -> TimedUnblockDuration? {
        resolvedDuration(for: group?.durationOverride ?? .appDefault)
    }

    func defaultKeyType(for group: AppGroup?) -> KeyType? {
        resolvedKeyType(for: group?.keyOverride ?? .appDefault)
    }
}
