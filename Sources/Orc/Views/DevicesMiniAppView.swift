import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Built-in "Devices" app: LAN delivery server switch, pairing, paired devices,
/// which apps go to devices, and logs coming back from them.
struct DevicesMiniAppView: View {
    @ObservedObject var store: AppStore
    @ObservedObject private var server = DeliveryServer.shared
    @State private var deviceToRevoke: DeliveryServer.PairedDevice?
    @State private var targetError: String?

    private static let phoneTargets: [DeliveryTarget] = [.web, .ios, .android]

    private var webApps: [MiniAppDefinition] {
        store.allMiniApps.filter { $0.runtimeWebManifest != nil && $0.runtimeFolderPath != nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                serverSection
                if server.isEnabled { pairingSection }
                devicesSection
                appsSection
                if !server.logs.isEmpty { logsSection }
            }
            .padding(16)
        }
        .confirmationDialog("Remove \(deviceToRevoke?.name ?? "device")?", isPresented: Binding(
            get: { deviceToRevoke != nil }, set: { if !$0 { deviceToRevoke = nil } }
        ), presenting: deviceToRevoke) { device in
            Button("Remove", role: .destructive) { server.revoke(device) }
        } message: { _ in
            Text("The device loses access right away. Pair it again to bring it back.")
        }
    }

    // MARK: Sections

    private var serverSection: some View {
        section("Local network") {
            Toggle(isOn: Binding(get: { server.isEnabled }, set: { server.setEnabled($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow devices on this Wi-Fi")
                    Text("Paired phones and browsers can open the apps you enable below. Off by default.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            if server.isEnabled {
                if let status = server.status {
                    Label(status, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                } else if let port = server.port, let host = server.addresses.first {
                    Text("http://\(host):\(String(port))")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var pairingSection: some View {
        section("Pair a device") {
            if let pairing = server.pairing, let url = server.pairingURL {
                HStack(alignment: .top, spacing: 16) {
                    if let image = Self.qrImage(url) {
                        Image(nsImage: image)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 150, height: 150)
                            .padding(8)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Scan with the phone camera, or open the address below and type the code.")
                            .font(.callout)
                        Text(pairing.code.chunked())
                            .font(.system(size: 28, weight: .semibold, design: .monospaced))
                            .textSelection(.enabled)
                        Text(url).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let left = max(0, Int(pairing.expiresAt.timeIntervalSince(context.date)))
                            Text("Expires in \(left / 60):\(String(format: "%02d", left % 60))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button("New code") { server.startPairing() }.controlSize(.small)
                    }
                }
            } else {
                HStack {
                    Text("Shows a QR code that works once, for 2 minutes.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Pair a device") { server.startPairing() }
                        .disabled(server.port == nil || server.addresses.isEmpty)
                }
            }
        }
    }

    private var devicesSection: some View {
        section("Paired devices") {
            if server.devices.isEmpty {
                Text("No devices yet.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(server.devices) { device in
                let online = server.onlineDevices.keys.contains(device.id)
                let openedApp = server.onlineDevices[device.id].flatMap { $0 }.flatMap { store.miniApp(with: $0) }
                HStack(spacing: 10) {
                    Circle().fill(online ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                    Image(systemName: Self.icon(for: device.target)).foregroundStyle(.secondary).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name)
                        Text(online ? (openedApp.map { "Open: \($0.name)" } ?? "On the app list") : lastSeen(device))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu("Open app") {
                        let apps = server.deliverableApps(for: device.target)
                        if apps.isEmpty { Text("No apps enabled for devices") }
                        ForEach(apps) { app in
                            Button(app.name) { server.open(app, on: device) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(!online)
                    Button(role: .destructive) { deviceToRevoke = device } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Remove device")
                }
                .padding(8)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var appsSection: some View {
        section("Apps on devices") {
            if webApps.isEmpty {
                Text("Only web apps can go to devices. Build one in Chat first.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(webApps) { app in
                let manifest = app.runtimeWebManifest
                let enabled = !(Set(manifest?.targets ?? []).isDisjoint(with: Self.phoneTargets))
                let missing = manifest?.unavailablePermissions(on: .web) ?? []
                Toggle(isOn: Binding(get: { enabled }, set: { setPhones($0, for: app) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                        if !missing.isEmpty {
                            Text("Not on devices: " + missing.map(\.rawValue).joined(separator: ", "))
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if manifest?.backend != nil {
                            Text("Its backend runs on this Mac, so it works on devices only while the Mac is on.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.switch)
            }
            if let targetError {
                Text(targetError).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var logsSection: some View {
        section("Device logs") {
            HStack {
                Spacer()
                Button("Clear") { server.clearLogs() }.controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(server.logs.suffix(100).reversed()) { line in
                    Text("\(line.date.formatted(date: .omitted, time: .standard))  \(line.device) · \(line.app)  \(line.text)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(line.level == "error" ? .red : line.level == "warn" ? .orange : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: Helpers

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }

    private func setPhones(_ on: Bool, for app: MiniAppDefinition) {
        var targets = Set(app.runtimeWebManifest?.targets ?? [.mac])
        if on { targets.formUnion(Self.phoneTargets) } else { targets.subtract(Self.phoneTargets) }
        do {
            try store.setDeliveryTargets(Array(targets), for: app)
            targetError = nil
        } catch {
            targetError = "Could not update \(app.name): \(error.localizedDescription)"
        }
    }

    private func lastSeen(_ device: DeliveryServer.PairedDevice) -> String {
        guard let date = device.lastSeen else { return "Offline" }
        return "Last seen " + date.formatted(.relative(presentation: .named))
    }

    private static func icon(for target: DeliveryTarget) -> String {
        switch target {
        case .ios: "iphone"
        case .android: "smartphone"
        case .tv: "tv"
        default: "globe"
        }
    }

    private static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

private extension String {
    /// "123456" -> "123 456"
    func chunked() -> String {
        count == 6 ? prefix(3) + " " + suffix(3) : self
    }
}
