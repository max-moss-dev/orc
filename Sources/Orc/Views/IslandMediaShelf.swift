import AppKit
import QuickLookThumbnailing
import SwiftUI

/// The warm glow of everything media in the island: the pad, a hovered thumbnail.
enum IslandMediaStyle {
    static let accent = Color(hue: 0.085, saturation: 0.42, brightness: 1)
}

/// The island's "lamp" palette. The island stays black (it has to melt into the camera notch, in light and dark mode
/// alike), so warmth comes from what sits on it: text and icons in a soft cream instead of screen white, hover plates
/// and tracks tinted toward amber, and a faint ember glow at the bottom of the open island.
enum IslandLamp {
    /// Text and icons: warm white, like paper under a lamp.
    static let cream = Color(red: 1, green: 0.965, blue: 0.915)
    /// Plates, tracks and hairlines, used at low opacity: a little more amber so it still reads warm at 6–16%.
    static let warm = Color(red: 1, green: 0.91, blue: 0.8)
    /// The lamp itself: glows, the empty states' marks.
    static let glow = IslandMediaStyle.accent
    /// The bottom of the open island, a dark amber the black fades into.
    static let ember = Color(red: 0.2, green: 0.12, blue: 0.05)
    /// Dark text on a cream or amber fill.
    static let ink = Color(red: 0.13, green: 0.09, blue: 0.05)
    /// Hover and press feedback.
    static let hover = Animation.easeOut(duration: 0.16)
    /// Titles and figures use the rounded system face: softer, friendlier digits.
    static func title(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

// MARK: Items

/// One library item as the shelf shows it, with where its content lives on disk.
struct IslandShelfItem: Identifiable, Equatable {
    let id: String
    let name: String
    /// image, video, audio, file or link.
    let kind: String
    /// The stored file (nil for a link).
    let fileURL: URL?
    /// A link's address.
    let link: URL?
    /// A link's preview picture.
    let thumbURL: URL?

    var symbol: String {
        switch kind {
        case "video": "play.fill"
        case "audio": "waveform"
        case "link": "link"
        case "image": "photo"
        default: "doc.fill"
        }
    }
}

@MainActor
enum IslandShelfSource {
    /// The newest items of a kind (nil: all). Uses only `list` and the library's folder; never writes.
    static func load(kind: String?, limit: Int = 60) -> [IslandShelfItem] {
        let library = MediaLibrary.shared
        var params: [String: Any] = ["limit": limit]
        if let kind { params["kind"] = kind }
        guard let rows = (try? library.list(params: params))?["items"] as? [[String: Any]] else { return [] }
        let folder = library.root.appendingPathComponent("files", isDirectory: true)
        var files: [String: URL] = [:], thumbs: [String: URL] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
            let url = folder.appendingPathComponent(name)
            switch parts.count > 1 ? parts[1] : "" {
            case "thumb": thumbs[parts[0]] = url
            case "link": continue
            default: files[parts[0]] = url
            }
        }
        return rows.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            let kind = row["kind"] as? String ?? "file"
            let link = kind == "link" ? (row["url"] as? String).flatMap(URL.init(string:)) : nil
            let file = kind == "link" ? nil : files[id]
            guard file != nil || link != nil else { return nil }
            return IslandShelfItem(id: id, name: row["name"] as? String ?? "File", kind: kind,
                                   fileURL: file, link: link, thumbURL: thumbs[id])
        }
    }
}

/// Thumbnails for the shelf and the pad, made by Quick Look (images, video frames, PDFs) and kept in memory.
@MainActor
final class IslandThumbnails: ObservableObject {
    static let shared = IslandThumbnails()
    @Published private(set) var images: [String: NSImage] = [:]
    private var pending = Set<String>()

    func request(_ key: String, url: URL, side: CGFloat = 160) {
        guard images[key] == nil, !pending.contains(key) else { return }
        pending.insert(key)
        if url.pathExtension == "thumb" {
            images[key] = NSImage(contentsOf: url)
            pending.remove(key)
            return
        }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            let image = representation?.nsImage
            Task { @MainActor in
                self.pending.remove(key)
                self.images[key] = image ?? NSWorkspace.shared.icon(forFile: url.path)
            }
        }
    }

    func request(_ item: IslandShelfItem) {
        if let url = item.fileURL ?? item.thumbURL { request(item.id, url: item.thumbURL ?? url) }
    }
}

// MARK: Shelf

/// The Library in the island: the newest files as thumbnails, each one dragged straight into another app (a chat
/// field, a mail, a browser upload) as the real file, with a lifted card under the pointer.
struct IslandMediaShelf: View {
    let app: MiniAppDefinition
    @ObservedObject var service: IslandService
    @ObservedObject var store: AppStore
    let visible: Bool

    @State private var items: [IslandShelfItem] = []
    @State private var loaded = false
    @State private var filter: String?
    @State private var closedForDrag = false
    @ObservedObject private var thumbnails = IslandThumbnails.shared
    @Namespace private var chipSpace

    private static let filters: [(title: String, kind: String?)] = [("All", nil), ("Photos", "image"), ("Video", "video"), ("Audio", "audio")]
    private let columns = Array(repeating: GridItem(.fixed(IslandGeometry.mediaShelfTile), spacing: 8), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("Drag into any app", systemImage: "hand.draw")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(IslandLamp.cream.opacity(0.5))
                    .labelStyle(.titleAndIcon)
                Spacer(minLength: 8)
                ForEach(Self.filters, id: \.title) { option in
                    chip(option.title, selected: filter == option.kind) {
                        withAnimation(OrcMotion.snappy) { filter = option.kind }
                        reload()
                    }
                }
            }
            .frame(height: 22)

            if items.isEmpty && loaded {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            IslandShelfTile(item: item, image: thumbnails.images[item.id],
                                            onOpen: { open() },
                                            onDelete: { confirmDelete(item) },
                                            onMoved: moved, onEnded: { closedForDrag = false })
                                .modifier(IslandMotion.Stagger(index: index, shown: visible))
                                .onAppear { thumbnails.request(item) }
                        }
                    }
                    .padding(.bottom, 4)
                }
                .frame(height: IslandGeometry.mediaShelfTile * 2 + 8 + 14)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(height: IslandGeometry.mediaShelfHeight, alignment: .top)
        .task(id: visible) {
            // Apps add files while the shelf is open; a light poll keeps it current without a library change feed.
            reload()
            while visible, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                reload()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .orcMediaLibraryChanged)) { _ in reload() }
        .contextMenu { IslandAppContextMenu(appID: app.id, store: store) }
    }

    /// Empty: the pad's dashed ring in lamplight, saying where files come from.
    private var emptyState: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [IslandLamp.glow.opacity(0.24), .clear], center: .center, startRadius: 2, endRadius: 34))
                    .frame(width: 68, height: 68)
                Circle()
                    .strokeBorder(IslandLamp.glow.opacity(0.5), style: StrokeStyle(lineWidth: 1.25, dash: [3, 4]))
                    .frame(width: 46, height: 46)
                Image(systemName: filter == nil ? "tray.and.arrow.down" : "line.3.horizontal.decrease")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(IslandLamp.glow)
            }
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(filter == nil ? "Your Library is empty" : "Nothing of this kind yet")
                    .font(IslandLamp.title(14)).foregroundStyle(IslandLamp.cream)
                Text("Carry a photo, video or song to the notch and let go to park it here.")
                    .font(.system(size: 12)).foregroundStyle(IslandLamp.cream.opacity(0.58))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 300, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: IslandGeometry.mediaShelfTile * 2, alignment: .center)
        .modifier(IslandMotion.Stagger(index: 0, shown: visible))
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(IslandLamp.cream.opacity(selected ? 1 : 0.6))
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background {
                    // The selected plate slides between the chips on the filter's spring.
                    if selected {
                        Capsule().fill(IslandLamp.warm.opacity(0.16))
                            .overlay(Capsule().strokeBorder(IslandLamp.warm.opacity(0.12), lineWidth: 0.5))
                            .matchedGeometryEffect(id: "filter", in: chipSpace)
                    } else {
                        Capsule().fill(IslandLamp.warm.opacity(0.04))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func reload() {
        let next = IslandShelfSource.load(kind: filter)
        loaded = true
        if next != items { withAnimation(OrcMotion.gentle) { items = next } }
    }

    private func open() {
        IslandController.shared.close(store: store)
        service.openApp(app.id, store: store)
    }

    private func confirmDelete(_ item: IslandShelfItem) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete from Library?"
        alert.informativeText = "“\(item.name)” will be removed from Library and every group it belongs to."
        alert.addButton(withTitle: "Keep")
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            _ = try MediaLibrary.shared.delete(params: ["id": item.id], appID: CoreMiniApps.mediaID, manage: true)
            SurfacePages.emit(appID: app.id, zone: .main, type: "media-deleted", data: ["id": item.id])
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Carried out of the island: it tucks itself away so the place to drop is free (unless pinned).
    private func moved(_ point: NSPoint) {
        guard !closedForDrag, !service.pinned, service.isOpen else { return }
        guard !service.islandRect(in: store).insetBy(dx: -20, dy: -20).contains(point) else { return }
        closedForDrag = true
        IslandController.shared.close(store: store)
    }
}

/// One thumbnail. Hover lights its edge and shows its name; pressing sinks it a little; dragging leaves a ghost behind.
private struct IslandShelfTile: View {
    let item: IslandShelfItem
    let image: NSImage?
    let onOpen: () -> Void
    let onDelete: () -> Void
    let onMoved: (NSPoint) -> Void
    let onEnded: () -> Void

    @State private var hovering = false
    @State private var pressed = false
    @State private var lifted = false

    private let side = IslandGeometry.mediaShelfTile

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            artwork
            LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .center, endPoint: .bottom)
                .opacity(hovering ? 1 : 0)
            Text(item.name)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(IslandLamp.cream)
                .lineLimit(1)
                .padding(.horizontal, 6).padding(.bottom, 5)
                .opacity(hovering ? 1 : 0)
                .offset(y: hovering ? 0 : 4)
            if item.kind == "video" || item.kind == "audio" || item.kind == "link" {
                Image(systemName: item.symbol)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(IslandLamp.cream)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(.black.opacity(0.55)))
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(hovering ? IslandLamp.glow.opacity(0.8) : IslandLamp.warm.opacity(0.08), lineWidth: hovering ? 1.5 : 0.5)
        )
        .shadow(color: IslandMediaStyle.accent.opacity(hovering && !lifted ? 0.38 : 0), radius: 10)
        .scaleEffect(pressed ? 0.94 : 1)
        .opacity(lifted ? 0.3 : 1)
        .saturation(lifted ? 0 : 1)
        .animation(OrcMotion.press, value: pressed)
        .animation(OrcMotion.snappy, value: hovering)
        .animation(OrcMotion.gentle, value: lifted)
        .overlay(
            IslandMediaDragSurface(item: item, image: image,
                                   onHover: { hovering = $0 },
                                   onPress: { pressed = $0 },
                                   onClick: onOpen,
                                   onDelete: onDelete,
                                   onLift: { up in
                                       lifted = up
                                       if !up { onEnded() }
                                   },
                                   onMoved: onMoved)
        )
        .help(item.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityHint("Drag into another app, or click to open the Library")
        .accessibilityAction(named: Text("Delete from Library")) { onDelete() }
    }

    @ViewBuilder private var artwork: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: side, height: side)
                .transition(.opacity)
        } else {
            ZStack {
                IslandLamp.warm.opacity(0.07)
                Image(systemName: item.symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(IslandLamp.cream.opacity(0.45))
            }
        }
    }
}

// MARK: Dragging out

/// The tile's mouse handling in AppKit, because a SwiftUI `onDrag` cannot set the drag's look, follow it across the
/// screen or tell when it lands: an `NSDraggingSource` that writes the real file (a readable copy, see
/// `IslandShelfDrag.writer`) and carries a rendered card.
struct IslandMediaDragSurface: NSViewRepresentable {
    let item: IslandShelfItem
    let image: NSImage?
    let onHover: (Bool) -> Void
    let onPress: (Bool) -> Void
    let onClick: () -> Void
    let onDelete: () -> Void
    let onLift: (Bool) -> Void
    let onMoved: (NSPoint) -> Void

    func makeNSView(context: Context) -> IslandMediaDragView {
        let view = IslandMediaDragView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: IslandMediaDragView, context: Context) {
        view.item = item
        view.image = image
        view.onHover = onHover
        view.onPress = onPress
        view.onClick = onClick
        view.onDelete = onDelete
        view.onLift = onLift
        view.onMoved = onMoved
    }
}

final class IslandMediaDragView: NSView, NSDraggingSource {
    var item: IslandShelfItem?
    var image: NSImage?
    var onHover: ((Bool) -> Void)?
    var onPress: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onDelete: (() -> Void)?
    var onLift: ((Bool) -> Void)?
    var onMoved: ((NSPoint) -> Void)?

    private var downPoint: NSPoint?
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard item != nil else { return nil }
        let menu = NSMenu()
        let delete = NSMenuItem(title: "Delete from Library…", action: #selector(chooseDelete), keyEquivalent: "")
        delete.target = self
        delete.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        menu.addItem(delete)
        return menu
    }

    @objc private func chooseDelete() {
        DispatchQueue.main.async { [onDelete] in onDelete?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        downPoint = event.locationInWindow
        dragging = false
        onPress?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let start = downPoint else { return }
        let moved = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
        guard moved > 4 else { return }
        dragging = true
        onPress?(false)
        beginDrag(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        onPress?(false)
        if !dragging, downPoint != nil { onClick?() }
        downPoint = nil
        dragging = false
    }

    private func beginDrag(with event: NSEvent) {
        guard let item, let writer = IslandShelfDrag.writer(for: item) else {
            NSSound.beep()
            return
        }
        let card = IslandShelfDrag.card(for: item, image: image)
        let point = convert(event.locationInWindow, from: nil)
        let frame = NSRect(x: point.x - card.size.width / 2, y: point.y - card.size.height / 2,
                           width: card.size.width, height: card.size.height)
        let dragItem = NSDraggingItem(pasteboardWriter: writer)
        dragItem.setDraggingFrame(frame, contents: card)
        let session = beginDraggingSession(with: [dragItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        IslandController.shared.isDraggingFromShelf = true
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        onHover?(false)
        onLift?(true)
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        onMoved?(screenPoint)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        IslandController.shared.isDraggingFromShelf = false
        if operation != [] { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        onLift?(false)
    }
}

@MainActor
enum IslandShelfDrag {
    /// Where readable copies for dragging live. Stored files are named by id; the copy carries the item's own name so
    /// the receiving app shows "Sunset.jpg", not a UUID. On APFS the copy is a clone and takes no extra space.
    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("OrcMediaDrag", isDirectory: true)
    }

    static func readableName(_ name: String, storedExtension: String) -> String {
        var clean = name.components(separatedBy: CharacterSet(charactersIn: "/:\\\0")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || clean.hasPrefix(".") { clean = "file" + clean }
        if (clean as NSString).pathExtension.isEmpty, !storedExtension.isEmpty { clean += "." + storedExtension }
        return String(clean.suffix(160))
    }

    static func writer(for item: IslandShelfItem) -> NSPasteboardWriting? {
        if let link = item.link { return link as NSURL }
        guard let file = item.fileURL else { return nil }
        let manager = FileManager.default
        let target = folder.appendingPathComponent(item.id, isDirectory: true)
            .appendingPathComponent(readableName(item.name, storedExtension: file.pathExtension))
        if !manager.fileExists(atPath: target.path) {
            do {
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: file, to: target)
            } catch {
                return file as NSURL
            }
        }
        return target as NSURL
    }

    /// The card under the pointer: the thumbnail lifted on a soft shadow, with the name below it.
    static func card(for item: IslandShelfItem, image: NSImage?) -> NSImage {
        let renderer = ImageRenderer(content: IslandDragCard(item: item, image: image))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        return renderer.nsImage ?? image ?? NSWorkspace.shared.icon(for: .data)
    }
}

private struct IslandDragCard: View {
    let item: IslandShelfItem
    let image: NSImage?

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color(red: 0.17, green: 0.15, blue: 0.13)
                    Image(systemName: item.symbol).font(.system(size: 28, weight: .medium)).foregroundStyle(IslandLamp.cream.opacity(0.7))
                }
            }
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(IslandLamp.cream.opacity(0.85), lineWidth: 1.5))
            .rotationEffect(.degrees(-3))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            Text(item.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(IslandLamp.cream)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .frame(maxWidth: 140)
                .background(Capsule().fill(Color.black.opacity(0.72)))
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(16)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: Helipad

/// The landing pad that slides out of the notch for a carried file: a ring that glows warmer as the file comes
/// closer, the carried thumbnails settling onto it, and a check once they are in the library.
struct IslandHelipadView: View {
    let helipad: IslandHelipad
    @ObservedObject private var thumbnails = IslandThumbnails.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var proximity: CGFloat { helipad.stage == .approaching ? helipad.proximity : 1 }
    /// The content arrives once the pad has slid out far enough to hold it.
    private var reveal: CGFloat { min(max((proximity - 0.35) / 0.5, 0), 1) }
    private var armed: Bool { helipad.armed || helipad.stage != .approaching }
    private var accent: Color { IslandMediaStyle.accent }

    var body: some View {
        HStack(spacing: 14) {
            pad
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(IslandLamp.title(14))
                    .foregroundStyle(IslandLamp.cream)
                Text(subtitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(IslandLamp.cream.opacity(0.58))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .id(titleKey)
            .transition(OrcMotion.arrive)
            .frame(maxWidth: 190, alignment: .leading)
        }
        .opacity(reveal)
        .offset(y: (1 - reveal) * -10)
        .blur(radius: (1 - reveal) * 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(OrcMotion.snappy, value: armed)
        .animation(OrcMotion.bouncy, value: helipad.stage)
        .onAppear { requestThumbnails() }
        .onChange(of: helipad.items) { _ in requestThumbnails() }
        .accessibilityElement(children: .combine)
    }

    private var pad: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [accent.opacity(armed ? 0.55 : 0.18 + 0.2 * proximity), .clear],
                                     center: .center, startRadius: 4, endRadius: 44))
                .frame(width: 88, height: 88)
                .blur(radius: 6)
            Circle()
                .strokeBorder(accent.opacity(armed ? 0.95 : 0.45),
                              style: StrokeStyle(lineWidth: 1.5, dash: armed ? [] : [3, 4]))
                .frame(width: 54, height: 54)
                .rotationEffect(.degrees(armed ? 90 : 0))
            if case .parked = helipad.stage, !reduceMotion {
                IslandSaveWaves(color: accent)
                    .transition(.identity)
            }
            center
        }
        .frame(width: 60, height: 60)
    }

    @ViewBuilder private var center: some View {
        switch helipad.stage {
        case .parked:
            Image(systemName: "checkmark")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(IslandLamp.ink)
                .frame(width: 40, height: 40)
                .background(Circle().fill(accent))
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        case .failed:
            Image(systemName: "exclamationmark")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(IslandLamp.cream)
                .frame(width: 40, height: 40)
                .background(Circle().fill(IslandLamp.warm.opacity(0.14)))
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        default:
            stack
        }
    }

    /// Up to three carried thumbnails fanned out; they settle flat onto the pad once it is armed.
    private var stack: some View {
        let shown = Array(helipad.items.compactMap(\.fileURL).prefix(3))
        return ZStack {
            if shown.allSatisfy({ thumbnails.images[$0.path] == nil }) {
                Image(systemName: helipad.items.first?.symbol ?? "arrow.down.to.line")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
                    .offset(y: armed ? 2 : -2)
            } else {
                ForEach(Array(shown.enumerated()), id: \.element) { index, url in
                    let spread = Double(index) - Double(shown.count - 1) / 2
                    Group {
                        if let image = thumbnails.images[url.path] {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            IslandLamp.warm.opacity(0.12)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(IslandLamp.cream.opacity(0.8), lineWidth: 1))
                    .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                    .rotationEffect(.degrees(armed ? spread * 4 : spread * 12))
                    .offset(x: CGFloat(spread) * (armed ? 4 : 9), y: armed ? 2 : -4)
                    .scaleEffect(helipad.stage == .landing ? 0.8 : 1)
                }
            }
        }
    }

    private var titleKey: String {
        switch helipad.stage {
        case .approaching: armed ? "armed" : "near"
        case .landing: "landing"
        case .parked: "parked"
        case .failed: "failed"
        }
    }

    private var title: String {
        switch helipad.stage {
        case .approaching: armed ? "Let go to park" : "Park in Library"
        case .landing: "Parking…"
        case .parked: "Parked in Library"
        case .failed: "Couldn't park that"
        }
    }

    private var subtitle: String {
        let count = helipad.items.count
        let label = count == 1 ? (helipad.items.first?.name ?? "") : "\(count) items"
        switch helipad.stage {
        case .approaching: return armed ? label : "Bring it over the pad"
        case .landing: return label
        case .parked(let parked): return parked == 1 ? "Drag it out from the notch any time" : "\(parked) items, ready on the shelf"
        case .failed(let message): return message
        }
    }

    private func requestThumbnails() {
        for url in helipad.items.compactMap(\.fileURL).prefix(3) { thumbnails.request(url.path, url: url, side: 80) }
    }
}

private struct IslandSaveWaves: View {
    let color: Color
    @State private var expanded = false

    var body: some View {
        ZStack {
            ForEach(0..<3) { index in
                Circle()
                    .strokeBorder(color, lineWidth: 1.5)
                    .frame(width: 44, height: 44)
                    .scaleEffect(expanded ? 2.05 : 0.88)
                    .opacity(expanded ? 0 : 0.78)
                    .animation(.easeOut(duration: 0.72).delay(Double(index) * 0.14), value: expanded)
            }
        }
        .task {
            await Task.yield()
            expanded = true
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
