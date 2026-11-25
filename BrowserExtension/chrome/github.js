(() => {
    let last = "";
    function trackActionsPage() {
        const current = location.pathname;
        if (current === last) return;
        last = current;
        if (/^\/[^/]+\/[^/]+\/actions(?:\/|$)/.test(current)) {
            chrome.runtime.sendMessage({type: "github-page"}).catch(() => {});
        }
    }
    document.addEventListener("turbo:load", trackActionsPage);
    document.addEventListener("pjax:end", trackActionsPage);
    window.addEventListener("popstate", trackActionsPage);
    trackActionsPage();
})();
