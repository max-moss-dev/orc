(() => {
    let last = null;
    let pending;

    function meetState() {
        // Meet has used both material glyphs and accessible labels for the hang-up control.
        const controls = document.querySelectorAll('button, [role="button"]');
        const joined = Array.from(controls).some(button => {
            if (!button.getClientRects().length || button.getAttribute("aria-hidden") === "true") return false;
            const label = [button.getAttribute("aria-label"), button.getAttribute("data-tooltip"), button.title]
                .filter(Boolean).join(" ");
            return /\b(leave (the )?(call|meeting)|end (the )?call|hang up)\b/i.test(label)
                || !!button.querySelector('[data-icon^="call_end"]')
                || /\bcall_end(?:_rounded)?\b/.test(button.textContent);
        });
        return {joined, code: location.pathname.slice(1).replace(/\/$/, "")};
    }

    function check(heartbeat = false) {
        const current = meetState();
        const value = JSON.stringify(current);
        if (value === last && !(heartbeat && current.joined)) return;
        last = value;
        chrome.runtime.sendMessage({type: "meet", ...current}).catch(() => {});
    }

    new MutationObserver(() => {
        if (pending) return;
        pending = setTimeout(() => { pending = null; check(); }, 250);
    }).observe(document.documentElement, {subtree: true, childList: true, attributes: true, attributeFilter: ["aria-label", "aria-hidden", "data-tooltip", "hidden"]});
    setInterval(() => check(true), 20_000);
    check();
})();
