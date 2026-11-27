// Classifies pages of Pinterest, Instagram and YouTube so the extension can save them to the Orc library as links.
// Only the address is read. Nothing on the page is scraped beyond what the user clicked.

const pinterestHost = /(^|\.)pinterest\.com$/;
const instagramHost = /(^|\.)instagram\.com$/;
const youtubeHost = /(^|\.)youtube\.com$/;
const imageHosts = /(^|\.)(pinimg\.com|ytimg\.com|cdninstagram\.com|fbcdn\.net)$/;
const videoId = /^[A-Za-z0-9_-]{11}$/;

function parse(value) {
    try { return value instanceof URL ? value : new URL(value); } catch { return null; }
}

/** Returns {site, kind, url, id, thumbnailURL?} for a pin, a post, a reel, a video or a Short, otherwise null. */
export function classifyMedia(value) {
    const url = parse(value);
    if (!url || url.protocol !== "https:") return null;
    const host = url.hostname.toLowerCase();
    const parts = url.pathname.split("/").filter(Boolean);

    if (pinterestHost.test(host) && parts[0] === "pin" && /^\d{1,24}$/.test(parts[1] ?? "")) {
        return {site: "pinterest", kind: "pin", id: parts[1], url: `https://www.pinterest.com/pin/${parts[1]}/`};
    }
    if (instagramHost.test(host)) {
        // /p/CODE/, /reel/CODE/, /tv/CODE/ and the user-prefixed /name/p/CODE/ form.
        const at = parts.findIndex((part, i) => i <= 1 && ["p", "reel", "reels", "tv"].includes(part));
        const code = parts[at + 1];
        if (at >= 0 && /^[A-Za-z0-9_-]{5,32}$/.test(code ?? "")) {
            const kind = parts[at] === "p" ? "post" : "reel";
            return {site: "instagram", kind, id: code, url: `https://www.instagram.com/${kind === "post" ? "p" : "reel"}/${code}/`};
        }
        return null;
    }
    let id = null;
    let kind = "video";
    if (youtubeHost.test(host)) {
        if (parts[0] === "watch") id = url.searchParams.get("v");
        else if (parts[0] === "shorts") { id = parts[1]; kind = "short"; }
    } else if (host === "youtu.be") id = parts[0];
    if (id && videoId.test(id)) {
        return {
            site: "youtube", kind, id, thumbnailURL: `https://i.ytimg.com/vi/${id}/hqdefault.jpg`,
            url: kind === "short" ? `https://www.youtube.com/shorts/${id}` : `https://www.youtube.com/watch?v=${id}`,
        };
    }
    return null;
}

/** True for a picture address on a host the three sites serve their pictures from (https only). */
export function isSiteImage(value) {
    const url = parse(value);
    return !!url && url.protocol === "https:" && imageHosts.test(url.hostname.toLowerCase());
}

function clean(text, max) {
    return typeof text === "string" ? text.replace(/\s+/g, " ").trim().slice(0, max) : "";
}

/**
 * Builds the bridge message for one save. `hint` carries what the page or menu offered: {title, imageURL, linkURL, pageURL}.
 * The target is the first of linkURL and pageURL that classifies. Returns null when neither is a supported page.
 */
export function mediaMessage(hint, options = {}) {
    const target = classifyMedia(hint.linkURL) ?? classifyMedia(hint.pageURL);
    if (!target) return null;
    const picture = isSiteImage(hint.imageURL) ? hint.imageURL : null;
    const message = {
        op: "mediaSave", source: "browser-media", site: target.site, url: target.url,
        title: clean(hint.title, 160),
    };
    const thumbnail = target.thumbnailURL ?? picture;
    if (thumbnail) message.thumbnailURL = thumbnail;
    if (target.site === "pinterest" && options.saveImage && picture) {
        message.saveImage = true;
        message.imageURL = picture;
    }
    if (typeof options.collectionId === "string" && /^[0-9a-f-]{36}$/.test(options.collectionId)) {
        message.collectionId = options.collectionId;
    }
    return message;
}
