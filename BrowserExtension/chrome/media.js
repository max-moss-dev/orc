// "Save to Orc" button on pins, posts, reels, videos and Shorts of Pinterest, Instagram and YouTube.
// It reads only the address, the alt or title text and the picture address of the thing the pointer is on.
(() => {
    const supported = /^\/(?:pin\/\d+|p\/[\w-]{5,}|reel\/[\w-]{5,}|[\w.]+\/(?:p|reel)\/[\w-]{5,}|watch\b|shorts\/[\w-]{11})/;
    const pictureHost = /(?:pinimg\.com|ytimg\.com|cdninstagram\.com|fbcdn\.net)$/;
    let target = null;
    let hideTimer = 0;

    const host = document.createElement("div");
    host.style.cssText = "position:fixed;z-index:2147483647;display:none;top:0;left:0;";
    const shadow = host.attachShadow({mode: "closed"});
    shadow.innerHTML = `<style>
        button { all: unset; box-sizing: border-box; cursor: pointer; display: flex; align-items: center; gap: 6px;
            height: 30px; padding: 0 12px 0 10px; border-radius: 15px; font: 600 12.5px/1 system-ui, sans-serif; color: #fbf8f4;
            background: rgba(38, 33, 30, .82); backdrop-filter: blur(12px) saturate(1.3);
            box-shadow: 0 2px 10px rgba(0,0,0,.28), inset 0 0 0 .5px rgba(255,255,255,.18);
            transition: transform .16s ease, background .16s ease, opacity .16s ease; }
        button:hover { background: rgba(58, 50, 45, .94); transform: translateY(-1px); }
        button:active { transform: scale(.97); }
        button:focus-visible { outline: 2px solid #e8a07a; outline-offset: 2px; }
        button[data-state="done"] { background: rgba(70, 120, 92, .94); }
        button[data-state="error"] { background: rgba(150, 70, 62, .94); }
        svg { width: 14px; height: 14px; fill: none; stroke: currentColor; stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round; }
        @media (prefers-reduced-motion: reduce) { button { transition: none; } }
    </style>
    <button type="button" aria-label="Save to Orc library"><svg viewBox="0 0 16 16"><path d="M8 3v7M5 7.5 8 10.5l3-3M3.5 13h9"/></svg><span>Save to Orc</span></button>`;
    const button = shadow.querySelector("button");
    const label = shadow.querySelector("span");

    function show(next) {
        clearTimeout(hideTimer);
        target = next;
        const box = next.element.getBoundingClientRect();
        if (box.width < 90 || box.height < 70) return hide();
        button.dataset.state = "";
        label.textContent = "Save to Orc";
        host.style.display = "block";
        host.style.left = `${Math.max(4, Math.min(box.right - 122, innerWidth - 130))}px`;
        host.style.top = `${Math.max(4, Math.min(box.top + 8, innerHeight - 38))}px`;
        if (!host.isConnected) document.documentElement.append(host);
    }

    function hide() {
        host.style.display = "none";
        target = null;
    }

    function find(event) {
        if (event.composedPath().includes(host)) return null;
        const node = event.target instanceof Element ? event.target : null;
        const anchor = node?.closest("a[href]");
        if (anchor) {
            const url = new URL(anchor.href, location.href);
            const picture = anchor.querySelector("img");
            if (supported.test(url.pathname) && (picture || anchor.querySelector("video"))) {
                return {element: picture ?? anchor, linkURL: url.href, picture};
            }
        }
        const media = node?.closest("video, img");
        if (media && supported.test(location.pathname) && (media.tagName === "VIDEO" || pictureHost.test(new URL(media.currentSrc || media.src || "https://x.invalid", location.href).hostname))) {
            return {element: media, linkURL: location.href, picture: media.tagName === "IMG" ? media : null};
        }
        return null;
    }

    document.addEventListener("mouseover", event => {
        const found = find(event);
        if (found) show(found);
        else if (target && !event.composedPath().includes(host)) hideTimer = setTimeout(hide, 350);
    }, {passive: true});
    host.addEventListener("mouseenter", () => clearTimeout(hideTimer));
    addEventListener("scroll", () => { if (target) hide(); }, {passive: true, capture: true});

    button.addEventListener("click", async event => {
        event.preventDefault();
        event.stopPropagation();
        if (!target) return;
        const {linkURL, picture} = target;
        label.textContent = "Saving…";
        let reply;
        try {
            reply = await chrome.runtime.sendMessage({
                type: "media-save", linkURL,
                imageURL: picture?.currentSrc || picture?.src || "",
                title: picture?.alt || target.element.getAttribute("aria-label") || document.title,
            });
        } catch { reply = {error: "Extension unavailable"}; }
        button.dataset.state = reply?.ok ? "done" : "error";
        label.textContent = reply?.ok ? (reply.duplicate ? "Already saved" : "Saved") : (reply?.error ?? "Could not save").slice(0, 40);
        hideTimer = setTimeout(hide, 1600);
    });
})();
