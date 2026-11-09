import AppKit
import WebKit

/// Keeps the mouse pointer steady inside mini app web views, for every app, whatever its CSS does.
/// Pages that poll and rewrite the DOM under a resting pointer, or lift a card on :hover so its hit area
/// moves, or give text and icons inside a clickable area their own cursor, make the pointer flip between arrow, hand
/// and text cursor. This adds consistent pointer rules (the whole clickable area is one target), breaks hover
/// loops that need no mouse movement, and asks the host to refresh the pointer after DOM changes.
enum WebPointerStabilizer {
    static let handlerName = "orcPointer"

    static let script = """
    (function () {
      if (window.__orcPointerStable) return;
      window.__orcPointerStable = true;
      // In the orc-pointer layer: a normal declaration sits below the app's own CSS (the baseline: static text shows the
      // arrow, never the text cursor that flips between glyphs and gaps), while an !important one beats even the app's
      // !important rules (everything inside a clickable area shows the area's cursor).
      var one = ':where(button,[role="button"],[role="tab"],[role="menuitem"],a[href],summary,[data-orc-pointer-root])';
      var css = '@layer orc-pointer{html{cursor:default}' + one + ' *{cursor:inherit!important}}'
        + ':where([contenteditable]:not([contenteditable="false"])){cursor:text}'
        + ':where([data-cursor="pointer"]){cursor:pointer!important}'
        + ':where([data-cursor="text"]){cursor:text!important}'
        + ':where([data-cursor="grab"]){cursor:grab!important}'
        + ':where([data-cursor="grabbing"]){cursor:grabbing!important}'
        + ':where([data-cursor="move"]){cursor:move!important}'
        + ':where([data-cursor="not-allowed"]){cursor:not-allowed!important}'
        + ':where([data-cursor="crosshair"]){cursor:crosshair!important}'
        + ':where([data-cursor="ew-resize"]){cursor:ew-resize!important}'
        + ':where([data-cursor="ns-resize"]){cursor:ns-resize!important}'
        + ':where([data-cursor="default"]){cursor:default!important}'
        + ':where(button,[role="button"],[role="tab"],[role="menuitem"],summary,select,a[href],label[for],input[type="checkbox"],input[type="radio"],input[type="range"],input[type="submit"],input[type="button"],input[type="file"]){cursor:pointer}'
        + ':where(button,input,select,textarea,[role="button"]):where(:disabled,[aria-disabled="true"]){cursor:default}'
        + ':where(input:not([type]),input[type="text"],input[type="search"],input[type="email"],input[type="url"],input[type="password"],input[type="number"],textarea){cursor:text}'
        + ':where(button,[role="button"],summary){-webkit-user-select:none;user-select:none}'
        + ':where(button,[role="button"],[role="tab"],[role="menuitem"],a[href],summary) *{pointer-events:none}'
        + ':where(button,[role="button"],[role="tab"],[role="menuitem"],a[href],summary) :is(button,a[href],input,select,textarea,summary){pointer-events:auto}';
      function addStyle() {
        var s = document.createElement('style');
        s.setAttribute('data-orc', 'pointer');
        s.textContent = css;
        (document.head || document.documentElement).appendChild(s);
      }
      if (document.head) addStyle(); else document.addEventListener('DOMContentLoaded', addStyle, { once: true });

      var lastMove = 0, lastX = -1, lastY = -1, known = '', lastProbe = 0;
      function probe(el) { try { return getComputedStyle(el).cursor; } catch (e) { return ''; } }
      document.addEventListener('mousemove', function (e) {
        var now = performance.now();
        lastMove = now; lastX = e.clientX; lastY = e.clientY;
        if (now - lastProbe > 100) { lastProbe = now; known = probe(e.target); }
      }, true);

      // A hover effect that moves the element it is on makes mouseover/mouseout fire with no mouse movement.
      var flips = new WeakMap();
      function settle(el) {
        for (var n = el, depth = 0; n && n.nodeType === 1 && depth < 6; n = n.parentElement, depth++) {
          var cs = getComputedStyle(n);
          if (cs.transform !== 'none' || (cs.translate && cs.translate !== 'none') || (cs.scale && cs.scale !== 'none')) {
            n.style.setProperty('transform', 'none', 'important');
            n.style.setProperty('translate', 'none', 'important');
            n.style.setProperty('scale', 'none', 'important');
            n.style.setProperty('transition-property', 'opacity,box-shadow,background-color,border-color,color,filter', 'important');
          }
        }
      }
      function note(e) {
        var now = performance.now();
        if (now - lastMove < 80 || !(e.target instanceof Element)) return;
        var h = flips.get(e.target);
        if (!h) { h = []; flips.set(e.target, h); }
        h.push(now);
        while (h.length && now - h[0] > 1500) h.shift();
        if (h.length >= 6) { h.length = 0; settle(e.target); }
      }
      // A clickable container whose text or icon children set another cursor makes the pointer flip over thin glyphs.
      function promote(e) {
        var t = e.target;
        if (!(t instanceof Element) || getComputedStyle(t).cursor === 'pointer') return;
        for (var n = t.parentElement, d = 0; n && d < 8; n = n.parentElement, d++) {
          if (getComputedStyle(n).cursor === 'pointer') { n.setAttribute('data-orc-pointer-root', ''); return; }
        }
      }
      document.addEventListener('mouseover', promote, true);
      document.addEventListener('mouseover', note, true);
      document.addEventListener('mouseout', note, true);

      // After the DOM changes under a resting pointer, ask the host to refresh the pointer.
      var pending = false, lastAsk = 0;
      function ask() {
        pending = false;
        var now = performance.now();
        if (now - lastMove < 150 || now - lastAsk < 250 || !document.hasFocus()) return;
        // Refresh the pointer only when the page changed what the cursor should be under the resting pointer.
        var under = lastX >= 0 ? document.elementFromPoint(lastX, lastY) : null;
        if (under) { var now2 = probe(under); if (now2 === known) return; known = now2; }
        lastAsk = now;
        try { window.webkit.messageHandlers.orcPointer.postMessage(1); } catch (e) {}
      }
      new MutationObserver(function () {
        if (pending) return;
        pending = true;
        setTimeout(ask, 120);
      }).observe(document.documentElement, { childList: true, subtree: true, characterData: true });
    })();
    """
}

/// Passes the "DOM changed" signal on to the web view.
final class WebPointerMessageHandler: NSObject, WKScriptMessageHandler {
    weak var webView: OrcWebView?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        webView?.refreshPointer()
    }
}

final class OrcWebView: WKWebView {
    /// Pages of background tabs sit in the same spot as the visible one, only transparent. If they kept their mouse
    /// tracking, each would set its own pointer (often the arrow) as the mouse rests, and the pointer would blink
    /// between the visible page's cursor and theirs. A background page gives up its tracking areas until it is shown.
    var tracksMouse = true {
        didSet {
            guard oldValue != tracksMouse else { return }
            if tracksMouse {
                let areas = parkedAreas
                parkedAreas = []
                areas.forEach { super.addTrackingArea($0) }
            } else {
                parkedAreas.append(contentsOf: trackingAreas)
                trackingAreas.forEach { super.removeTrackingArea($0) }
            }
        }
    }
    private var parkedAreas: [NSTrackingArea] = []

    override func addTrackingArea(_ trackingArea: NSTrackingArea) {
        if tracksMouse { super.addTrackingArea(trackingArea) } else { parkedAreas.append(trackingArea) }
    }

    override func removeTrackingArea(_ trackingArea: NSTrackingArea) {
        parkedAreas.removeAll { $0 === trackingArea }
        super.removeTrackingArea(trackingArea)
    }

    override func mouseMoved(with event: NSEvent) {
        if tracksMouse { super.mouseMoved(with: event) }
    }

    /// A click on a page that is not focused yet (the island, a window behind another) acts at once instead of only
    /// focusing the page first.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func cursorUpdate(with event: NSEvent) {
        if tracksMouse { super.cursorUpdate(with: event) }
    }

    /// Reloads the app's page; set for the main page only. Offered in the right-click menu.
    var reloadAction: (() -> Void)?

    // The browser's own context menu (Back, Inspect Element) is dropped. The page still gets its `contextmenu`
    // event, so an app can offer its own right-click actions (calling `preventDefault` hides this menu entirely).
    // When the app has none, the menu is just Reload; Inspect Element is in Orc's options menu.
    /// Set for the main page: which app this is, so menu choices can act on it.
    var menuAppID: UUID?
    /// The right-click menu items the user pinned (`AppAction` raw values, plus "reload" and "tests"), in UserDefaults.
    static let menuDefaultsKey = "OrcPageMenuItems"
    static let menuDefault = ["reload"]

    static func pinnedMenuItems() -> [String] {
        guard let raw = UserDefaults.standard.string(forKey: menuDefaultsKey) else { return menuDefault }
        return raw.split(separator: ",").map(String.init)
    }

    private static let menuChoices: [(id: String, title: String, icon: String)] =
        [("reload", "Reload", "arrow.clockwise"), ("tests", "Run Tests", "checkmark.seal")]
        + AppAction.allCases.map { ($0.rawValue, $0.menuTitle, $0.icon) }

    // The browser's own context menu (Back, Inspect Element) is dropped. The page still gets its `contextmenu`
    // event, so an app can offer its own right-click actions (calling `preventDefault` hides this menu entirely).
    // When the app has none, the menu shows what the user pinned (Reload by default) and "Customize Menu" to pick more.
    /// Set for an island page: right-click gives the island's own menu for the app (open, show in the notch, keep,
    /// close), with Reload.
    var islandAppID: UUID?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()
        if let islandAppID {
            MainActor.assumeIsolated { IslandAppMenu.fill(menu, appID: islandAppID, reload: { [weak self] in self?.reload() }) }
            return
        }
        guard menuAppID != nil else { return }
        let pinned = Self.pinnedMenuItems()
        for choice in Self.menuChoices where pinned.contains(choice.id) {
            menu.addItem(menuItem(choice, action: #selector(runMenuChoice(_:))))
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let customize = NSMenuItem(title: "Customize Menu", action: nil, keyEquivalent: "")
        customize.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        let submenu = NSMenu()
        for choice in Self.menuChoices {
            let item = menuItem(choice, action: #selector(toggleMenuChoice(_:)))
            item.state = pinned.contains(choice.id) ? .on : .off
            submenu.addItem(item)
        }
        customize.submenu = submenu
        menu.addItem(customize)
    }

    private func menuItem(_ choice: (id: String, title: String, icon: String), action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: choice.title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = choice.id
        item.image = choice.icon == AppAction.gitHubIcon ? nil : NSImage(systemSymbolName: choice.icon, accessibilityDescription: nil)
        return item
    }

    @objc private func runMenuChoice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let appID = menuAppID else { return }
        if id == "reload" { reloadAction?(); return }
        NotificationCenter.default.post(name: .orcPageMenuAction, object: nil, userInfo: ["appID": appID, "action": id])
    }

    @objc private func toggleMenuChoice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        var pinned = Self.pinnedMenuItems()
        if let index = pinned.firstIndex(of: id) { pinned.remove(at: index) } else { pinned.append(id) }
        let order = Self.menuChoices.map(\.id)
        pinned.sort { (order.firstIndex(of: $0) ?? 0) < (order.firstIndex(of: $1) ?? 0) }
        UserDefaults.standard.set(pinned.joined(separator: ","), forKey: Self.menuDefaultsKey)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        // Who has keyboard focus after the click (debug level): a click that cannot move focus into the page shows up here.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
            LogStore.shared.record(.debug, source: "web", "Click in page: first responder \(responder), page is first responder: \(window.firstResponder === self), window key: \(window.isKeyWindow)")
        }
    }

    /// Opens the web inspector for this page, the same one "Inspect Element" opened.
    func showInspector() {
        (value(forKey: "_inspector") as? NSObject)?.perform(Selector(("show")))
    }

    /// Re-sends the current mouse position so WebKit recomputes the pointer after the page replaced nodes.
    func refreshPointer() {
        guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor else { return }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        guard bounds.contains(convert(inWindow, from: nil)),
              window.contentView?.hitTest(inWindow) != nil,
              let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: inWindow, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0
              ) else { return }
        window.postEvent(event, atStart: false)
    }
}

extension Notification.Name {
    /// The page's right-click menu chose an app action: userInfo has `appID` (UUID) and `action` (AppAction raw value or "tests").
    static let orcPageMenuAction = Notification.Name("orcPageMenuAction")
}
