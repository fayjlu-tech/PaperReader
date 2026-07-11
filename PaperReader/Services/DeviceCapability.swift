import Foundation

/// On-device inference needs roughly 2-2.5GB of headroom (model weights +
/// vision projector + KV cache) on top of whatever iOS and the rest of the
/// app already hold. Devices with less than ~8GB of total RAM are prone to
/// jetsam kills mid-generation and/or heavy thermal throttling that makes
/// local AI feel unusably slow — below that bar we steer users to BYOK
/// instead of letting them download a 1.6GB model that won't serve them well.
enum DeviceCapability {
    static var physicalMemoryGB: Double {
        Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    }

    /// iOS's `physicalMemory` reports noticeably less than the marketed
    /// figure (firmware/SoC reserve some before the OS ever sees it) —
    /// "8GB" devices have been observed reporting as low as ~7.6GB, not the
    /// full 8. 7.5 was too tight and wrongly excluded a real 8GB iPhone 17;
    /// 7.0 still cleanly clears nominal 6GB devices (which report ~5.8GB).
    static var supportsLocalModel: Bool {
        physicalMemoryGB >= 7.0
    }
}
