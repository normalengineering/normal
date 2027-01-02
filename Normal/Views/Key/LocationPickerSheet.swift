import CoreLocation
import MapKit
import SwiftUI

struct LocationPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocationService.self) private var locationService
    @EditAccess private var editState
    @Environment(ScreenTimeService.self) private var screenTimeService
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EditableKeys private var keys

    let kind: LocationRadiusKind
    var groupID: UUID?
    let onSave: (Double, Double, Double) -> Void

    @State private var pin: CLLocationCoordinate2D?
    @State private var radiusMeters: Double = 400
    @State private var currentLocation: CLLocation?
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var permissionDenied = false
    @State private var inspectedKey: Key?
    @State private var unblockAlert: UnblockAlert?

    private func deleteDisabledReason(for key: Key) -> LocalizedStringKey? {
        if editState == .checkingBlocks { return BlockedMessage.checking }
        if editState.isBlocked {
            return editState == .requiresKey ? "Unblock editing to delete keys." : BlockedMessage.deleteKeys
        }
        return deletionRestriction(for: key)
    }

    private func deletionRestriction(for key: Key) -> LocalizedStringKey? {
        if groupID != nil, key.groupID != groupID {
            return "Global keys can be deleted in the Keys tab."
        }
        if !Key.canDelete(key, in: keys) {
            return "Keep a global key that works on this device. Add another key before deleting this one."
        }
        return nil
    }

    private var existingZones: [Key] {
        Key.scoped(keys, toGroup: groupID)
            .filter { $0.type == .location && $0.radiusKind == kind && $0.coordinate != nil }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if permissionDenied {
                    LocationPermissionBanner()
                }

                LocationPickerMapView(
                    kind: kind,
                    zones: existingZones,
                    pin: $pin,
                    position: $position,
                    radiusMeters: radiusMeters,
                    onInspect: { inspectedKey = $0 }
                )

                if dynamicTypeSize.isAccessibilitySize {
                    ScrollView { radiusControls }
                        .scrollBounceBehavior(.basedOnSize)
                } else {
                    radiusControls
                }
            }
            .navigationTitle("Set Location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .fontWeight(.semibold)
                        .disabled(pin == nil)
                        .accessibilityIdentifier("locationPicker.saveButton")
                }
            }
            .sheet(item: $inspectedKey) { key in
                LocationKeyInfoSheet(
                    key: key,
                    currentLocation: currentLocation,
                    deleteDisabledReason: deleteDisabledReason(for: key),
                    onDelete: { delete(key) }
                )
                .unblockAlert($unblockAlert)
            }
            .task(initialResolve)
        }
    }

    private var radiusControls: some View {
        LocationRadiusControls(
            kind: kind,
            radiusMeters: $radiusMeters,
            canUseCurrentLocation: currentLocation != nil,
            hint: hint,
            onUseCurrentLocation: centerOnCurrent
        )
    }

    private var hint: String {
        if pin == nil {
            return existingZones.isEmpty
                ? "Tap the map to drop a pin, or use your location."
                : "Tap the map to add another area. Tap an existing area to view or delete it."
        }
        return "Drag the slider to size the area, then Save."
    }

    private func centerOnCurrent() {
        guard let currentLocation else { return }
        pin = currentLocation.coordinate
        position = .region(
            LocationCamera.focusRegion(
                around: currentLocation.coordinate,
                radiusMeters: radiusMeters
            ))
    }

    @MainActor
    private func initialResolve() async {
        if currentLocation == nil, let cached = locationService.cachedLocation {
            currentLocation = cached
            if pin == nil, existingZones.isEmpty {
                pin = cached.coordinate
            }
        }
        do {
            let location = try await locationService.currentLocation()
            currentLocation = location
            if pin == nil, existingZones.isEmpty {
                pin = location.coordinate
            }
        } catch LocationKeyError.denied, LocationKeyError.restricted {
            permissionDenied = true
        } catch {
            permissionDenied = false
        }
    }

    private func delete(_ key: Key) {
        guard deletionRestriction(for: key) == nil else {
            screenTimeService.notifyUpdate()
            return
        }
        if let failure = $editState.delete([key]) {
            unblockAlert = .deleteFailed(failure)
            return
        }
        inspectedKey = nil
    }

    private func save() {
        guard let pin else { return }
        onSave(pin.latitude, pin.longitude, radiusMeters)
        dismiss()
    }
}
