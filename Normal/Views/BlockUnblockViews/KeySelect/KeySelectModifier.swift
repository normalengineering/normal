import SwiftData
import SwiftUI

struct KeySelectModifier: ViewModifier {
    @Environment(QRService.self) private var qrService
    @Environment(LocationService.self) private var locationService
    @Environment(\.navigationCoordinator) private var navigation
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query private var keys: [Key]
    @Query private var allSettings: [Settings]

    @Binding var action: ProtectedAction?
    var defaultKeyType: KeyType?
    var requestedKeyType: KeyType?
    var keyGroupID: UUID?
    var requestID: UUID?
    var isKeySheetPresented: Binding<Bool>?

    @State private var flow = KeyCheckFlow(nfc: NFCService.shared, qr: QRService.shared)
    @State private var keepsMinimizedDetent = false

    private static let minimizedDetent = PresentationDetent.height(88)
    private static let sheetResizeTime: Duration = .seconds(1)
    private static let nfcPopupRiseTime: Duration = .milliseconds(500)

    private struct SheetID: Identifiable {
        let id: UUID
    }

    private struct Trigger: Equatable {
        let hasAction: Bool
        let requestID: UUID?
    }

    private var settings: Settings {
        allSettings.unwrapped
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: Trigger(hasAction: action != nil, requestID: requestID)) { _, trigger in
                if trigger.hasAction {
                    start()
                } else {
                    flow.hostCleared()
                }
            }
            .onChange(of: flow.finishedRequestID) { _, _ in action = nil }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                guard flow.stage == .scanningNFC else { return }
                Task {
                    try? await Task.sleep(for: Self.nfcPopupRiseTime)
                    flow.showMinimizedPicker()
                }
            }
            .onChange(of: flow.keySheetIsMinimized) { _, minimized in
                if minimized {
                    keepsMinimizedDetent = true
                } else {
                    Task {
                        try? await Task.sleep(for: Self.sheetResizeTime)
                        keepsMinimizedDetent = flow.keySheetIsMinimized
                    }
                }
            }
            .alert("Add a Key First", isPresented: missingKeyAlert, presenting: missingKey) { _ in
                Button("Not Now", role: .cancel) { flow.cancel() }
                Button("Go to Keys") {
                    flow.cancel()
                    navigation.show(.keys)
                }
            } message: { missingKey in
                Text(message(for: missingKey))
            }
            .sheet(item: keySheet, onDismiss: handleKeySheetDismissed) { _ in
                keySelectSheet
                    .onAppear {
                        isKeySheetPresented?.wrappedValue = true
                    }
            }
    }

    private var keySelectSheet: some View {
        NavigationStack {
            KeySelectView(
                availableKeyTypes: flow.request?.availableKeyTypes ?? [],
                allowBypass: flow.allowsBypass,
                onSelect: flow.choose,
                onBypass: { flow.requestBypass(skippingConfirmation: settings.skipBlockWithoutKeyConfirmation) }
            )
            .navigationDestination(isPresented: screen(.bypassConfirm, onBack: flow.returnFromBypassConfirm)) {
                BypassConfirmView { skipFuture in
                    if skipFuture {
                        settings.skipBlockWithoutKeyConfirmation = true
                    }
                    flow.confirmBypass()
                }
            }
            .navigationDestination(isPresented: screen(.qrScanner, onBack: {})) {
                QRScannerView(qrService: qrService)
                    .navigationBarBackButtonHidden()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", action: flow.promptCancelled)
                        }
                    }
                    .onAppear(perform: flow.scannerAppeared)
            }
            .navigationDestination(isPresented: screen(.location, onBack: {})) {
                if let check = flow.locationCheck {
                    LocationUnlockView(
                        keys: check.keys,
                        provider: locationService,
                        onVerified: { flow.locationVerified(requestID: check.requestID) },
                        onClose: flow.promptCancelled
                    )
                    .id(check.requestID)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: flow.cancel)
                }
            }
        }
        .presentationDetents(sheetDetents, selection: Binding(get: { sheetDetent }, set: { _ in }))
        .presentationBackgroundInteraction(
            allowsMinimizedDetent ? .enabled(upThrough: Self.minimizedDetent) : .automatic
        )
        .presentationDragIndicator(flow.sheetScreen == .bypassConfirm ? .visible : .hidden)
    }

    private var sheetDetent: PresentationDetent {
        if flow.keySheetIsMinimized {
            return Self.minimizedDetent
        }
        if dynamicTypeSize.isAccessibilitySize {
            return .large
        }
        return [.qrScanner, .location].contains(flow.sheetScreen) ? .large : .medium
    }

    private var allowsMinimizedDetent: Bool {
        keepsMinimizedDetent && flow.sheetScreen == .picker
    }

    private var sheetDetents: Set<PresentationDetent> {
        allowsMinimizedDetent ? [sheetDetent, Self.minimizedDetent] : [sheetDetent]
    }

    private var missingKey: KeyCheckFlow.MissingKey? {
        if case .missingKey(let missingKey) = flow.stage {
            return missingKey
        }
        return nil
    }

    private var missingKeyAlert: Binding<Bool> {
        Binding(
            get: { missingKey != nil },
            set: { if !$0 { flow.cancel() } }
        )
    }

    private func message(for missingKey: KeyCheckFlow.MissingKey) -> LocalizedStringKey {
        switch missingKey {
        case .noKeys:
            "You'll need a key to unblock your apps later."
        case .onlyGroupKeys:
            "Group keys only unblock their own group. Add a key in the Keys tab to block."
        case .noKeyToUnblock:
            "You'll need a key to unblock these apps."
        case .unsupportedOnDevice:
            flow.allowsBypass
                ? "None of your global keys work on this device. Add a QR code, barcode, or location key in the Keys tab."
                : "None of your registered keys work on this device. Add a QR code, barcode, or location key in the Keys tab."
        }
    }

    private var keySheet: Binding<SheetID?> {
        Binding(
            get: { flow.showsKeySheet ? flow.request.map { SheetID(id: $0.id) } : nil },
            set: { if $0 == nil { flow.keySheetClosed() } }
        )
    }

    private func screen(_ screen: KeyCheckFlow.SheetScreen, onBack: @escaping () -> Void) -> Binding<Bool> {
        Binding(
            get: { flow.sheetScreen == screen },
            set: { if !$0 { onBack() } }
        )
    }

    private func handleKeySheetDismissed() {
        isKeySheetPresented?.wrappedValue = false
        flow.keySheetDismissed()
    }

    private func start() {
        guard let action else { return }
        let scopedKeys = Key.scoped(keys, toGroup: keyGroupID)
        flow.start(
            KeyCheckFlow.Request(
                keys: scopedKeys,
                hasAnyGroupKey: keys.contains { $0.groupID != nil },
                keyGroupID: keyGroupID,
                availableKeyTypes: KeyType.selectable(registered: scopedKeys.map(\.type)),
                defaultKeyType: defaultKeyType,
                requestedKeyType: requestedKeyType
            ),
            action: action
        )
    }
}

extension View {
    func keySelect(
        action: Binding<ProtectedAction?>,
        defaultKeyType: KeyType? = nil,
        requestedKeyType: KeyType? = nil,
        keyGroupID: UUID? = nil,
        requestID: UUID? = nil,
        isKeySheetPresented: Binding<Bool>? = nil
    ) -> some View {
        modifier(
            KeySelectModifier(
                action: action,
                defaultKeyType: defaultKeyType,
                requestedKeyType: requestedKeyType,
                keyGroupID: keyGroupID,
                requestID: requestID,
                isKeySheetPresented: isKeySheetPresented
            ))
    }
}
