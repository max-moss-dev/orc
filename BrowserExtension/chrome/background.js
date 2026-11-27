import {githubRepository, meetingCode, workflowChanges} from "./activity.mjs";
import {mediaMessage} from "./media.mjs";

const host = "ai.orc.browser_activity";
const key = "activity";
const maxRepos = 5;
let queue = Promise.resolve();

function serial(operation) {
    const result = queue.then(operation);
    queue = result.catch(error => console.warn("Orc browser activity:", error.message));
    return result;
}

async function withState(operation) {
    const stored = await chrome.storage.local.get(key);
    const state = stored[key] ?? {repos: {}, ignored: [], meets: {}, outbox: {}, bridge: ""};
    const result = await operation(state);
    await chrome.storage.local.set({[key]: state});
    return result;
}

function enqueue(state, message) {
    const id = `${message.source}/${message.id}`;
    state.outbox[id] = message;
    if (Object.keys(state.outbox).length > 70) delete state.outbox[Object.keys(state.outbox)[0]];
}

async function deliver(state) {
    for (const [id, message] of Object.entries(state.outbox)) {
        let response;
        try { response = await chrome.runtime.sendNativeMessage(host, message); }
        catch {
            state.bridge = "Orc bridge unavailable. Check the local setup.";
            return;
        }
        if (!response?.ok) {
            state.bridge = response?.error ?? "Orc did not accept this activity.";
            if (state.bridge.includes("not allowed")) continue;
            return;
        }
        delete state.outbox[id];
        state.bridge = "Connected to Orc";
    }
}

async function pollRepo(state, repo, token) {
    const record = state.repos[repo];
    const headers = {Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"};
    if (token) headers.Authorization = `Bearer ${token}`;
    const interval = (token ? 1 : Math.max(2, Object.keys(state.repos).length + 1)) * 60_000;
    record.nextPoll = Date.now() + interval;
    try {
        const requestedAt = Date.now();
        const response = await fetch(`https://api.github.com/repos/${repo}/actions/runs?per_page=30`, {
            headers, cache: "no-store", redirect: "error", signal: AbortSignal.timeout(8_000),
        });
        if (!response.ok) {
            record.error = response.status === 404 ? "Repository unavailable. Private repositories need Actions read access."
                : response.status === 401 ? "GitHub rejected the token." : `GitHub returned ${response.status}.`;
            const reset = response.headers.get("x-ratelimit-remaining") === "0"
                ? Number(response.headers.get("x-ratelimit-reset")) * 1000 : 0;
            record.nextPoll = Math.max(record.nextPoll, Date.now() + 300_000, reset);
            return;
        }
        const {workflow_runs: runs} = await response.json();
        if (!Array.isArray(runs)) throw new Error("GitHub returned an unexpected response.");
        const changes = workflowChanges(repo, runs, record.runs, record.lastPoll);
        record.lastPoll = requestedAt;
        record.runs = changes.next;
        record.error = "";
        for (const message of changes.messages) enqueue(state, message);
    } catch (error) {
        record.error = error.name === "TimeoutError" ? "GitHub timed out." : "Could not reach GitHub.";
    }
}

async function poll(state) {
    const {githubToken} = await chrome.storage.local.get("githubToken");
    const due = Object.keys(state.repos).filter(repo => state.repos[repo].nextPoll <= Date.now());
    await Promise.all(due.map(repo => pollRepo(state, repo, githubToken)));
    await deliver(state);
}

function meetMessage(meet, ended = false) {
    return {
        op: "browserUpdate", source: "google-meet", id: meet.id, title: ended ? "Google Meet ended" : "Google Meet",
        subtitle: meet.code, url: `https://meet.google.com/${meet.code}`,
        icon: "video.fill", level: ended ? "attention" : "live", status: ended ? "success" : "information",
        startedAt: ended ? undefined : meet.startedAt,
    };
}

function endMeeting(state, tab) {
    const meet = state.meets[tab];
    if (!meet) return;
    delete state.meets[tab];
    enqueue(state, meetMessage(meet, true));
}

function handleMeet(state, message, sender) {
    const tab = sender.tab?.id;
    const url = sender.url ? new URL(sender.url) : null;
    const code = meetingCode(url);
    if (!code || !Number.isInteger(tab) || typeof message.joined !== "boolean") return;
    const previous = state.meets[tab];
    if (previous && (previous.code !== code || !message.joined)) endMeeting(state, tab);
    if (!message.joined) return;
    const meet = state.meets[tab] ?? {id: `meet-${tab}-${Date.now()}`, code, startedAt: Date.now()};
    state.meets[tab] = meet;
    enqueue(state, meetMessage(meet));
}

async function handleMessage(message, sender) {
    return withState(async state => {
        const extensionPage = sender.url === chrome.runtime.getURL("popup.html");
        if (message?.type === "meet") {
            handleMeet(state, message, sender);
            await deliver(state);
        } else if (message?.type === "github-page") {
            const url = sender.url ? new URL(sender.url) : null;
            const repo = githubRepository(url);
            if (repo && !state.repos[repo] && !state.ignored.includes(repo) && Object.keys(state.repos).length < maxRepos) {
                state.repos[repo] = {runs: {}, nextPoll: 0, error: ""};
                await poll(state);
            }
        } else if (extensionPage && message?.type === "add") {
            const repo = typeof message.repo === "string" ? message.repo.trim().toLowerCase() : "";
            if (!/^[a-z0-9-]+\/[a-z0-9_.-]+$/.test(repo)) return {error: "Enter a GitHub repository as owner/repo."};
            if (!state.repos[repo] && Object.keys(state.repos).length >= maxRepos) return {error: "You can track up to five repositories."};
            state.ignored = state.ignored.filter(name => name !== repo);
            state.repos[repo] ??= {runs: {}, nextPoll: 0, error: ""};
            await poll(state);
        } else if (extensionPage && message?.type === "settings") {
            const {githubToken} = await chrome.storage.local.get("githubToken");
            return {repos: state.repos, bridge: state.bridge, hasToken: !!githubToken, meetingCount: Object.keys(state.meets).length};
        } else if (extensionPage && message?.type === "token" && typeof message.value === "string" && message.value.length <= 512) {
            const githubToken = message.value.trim();
            if (githubToken) await chrome.storage.local.set({githubToken});
            else await chrome.storage.local.remove("githubToken");
            for (const repo of Object.values(state.repos)) repo.nextPoll = 0;
            await poll(state);
        } else if (extensionPage && message?.type === "remove" && Object.hasOwn(state.repos, message.repo)) {
            const repo = state.repos[message.repo];
            delete state.repos[message.repo];
            state.ignored = [...state.ignored.filter(name => name !== message.repo), message.repo].slice(-100);
            for (const [id, status] of Object.entries(repo.runs)) {
                if (status.active) enqueue(state, {op: "browserEnd", source: "github-actions", id: `run-${id}`});
            }
            await deliver(state);
        }
        return {ok: true};
    });
}

const mediaSites = ["https://www.pinterest.com/*", "https://*.pinterest.com/*", "https://www.instagram.com/*", "https://www.youtube.com/*", "https://m.youtube.com/*"];
const mediaDefaults = {collectionId: "", saveImage: false};

async function mediaOptions() {
    const stored = await chrome.storage.local.get("mediaOptions");
    return {...mediaDefaults, ...stored.mediaOptions};
}

async function bridge(message) {
    try { return await chrome.runtime.sendNativeMessage(host, message) ?? {error: "No reply from Orc."}; }
    catch { return {error: "Orc bridge unavailable. Check the local setup."}; }
}

async function saveMedia(hint) {
    const message = mediaMessage(hint, await mediaOptions());
    if (!message) return {error: "This is not a Pinterest pin, Instagram post or YouTube video."};
    const reply = await bridge(message);
    return reply.ok ? {ok: true, duplicate: reply.duplicate === true, imageSaved: reply.imageSaved === true} : {error: reply.error ?? "Orc did not save it."};
}

function flash(tab, result) {
    const tabId = Number.isInteger(tab?.id) ? tab.id : undefined;
    chrome.action.setBadgeBackgroundColor({color: result.ok ? "#467a5c" : "#96463e", tabId});
    chrome.action.setBadgeText({text: result.ok ? "OK" : "!", tabId});
    setTimeout(() => chrome.action.setBadgeText({text: "", tabId}), 2500);
}

async function handleMedia(message, sender) {
    const extensionPage = sender.url === chrome.runtime.getURL("popup.html");
    if (message.type === "media-save" && sender.tab && sender.url) {
        return saveMedia({pageURL: sender.url, linkURL: message.linkURL, imageURL: message.imageURL, title: message.title});
    }
    if (!extensionPage) return {error: "Not allowed."};
    if (message.type === "media-save-active") {
        const [tab] = await chrome.tabs.query({active: true, currentWindow: true});
        return saveMedia({pageURL: tab?.url, title: tab?.title});
    }
    if (message.type === "media-groups") {
        const reply = await bridge({op: "mediaGroups", source: "browser-media"});
        return reply.ok ? {groups: reply.groups ?? [], options: await mediaOptions()} : {error: reply.error ?? "Orc did not answer.", options: await mediaOptions()};
    }
    if (message.type === "media-options") {
        const options = {collectionId: typeof message.collectionId === "string" ? message.collectionId.slice(0, 64) : "", saveImage: message.saveImage === true};
        await chrome.storage.local.set({mediaOptions: options});
        return {ok: true};
    }
    return {error: "Unknown request."};
}

chrome.runtime.onInstalled.addListener(() => {
    chrome.contextMenus.removeAll(() => chrome.contextMenus.create({
        id: "orc-save-media", title: "Save to Orc library", contexts: ["page", "image", "video", "link"], documentUrlPatterns: mediaSites,
    }));
});
chrome.contextMenus.onClicked.addListener(async (info, tab) => {
    if (info.menuItemId !== "orc-save-media") return;
    flash(tab, await saveMedia({pageURL: info.pageUrl, linkURL: info.linkUrl, imageURL: info.srcUrl, title: tab?.title}));
});

chrome.runtime.onMessage.addListener((message, sender, reply) => {
    if (typeof message?.type === "string" && message.type.startsWith("media-")) {
        handleMedia(message, sender).then(reply, error => reply({error: error.message}));
        return true;
    }
    serial(() => handleMessage(message, sender)).then(reply, error => reply({error: error.message}));
    return true;
});
chrome.tabs.onRemoved.addListener(tab => serial(() => withState(async state => {
    endMeeting(state, tab);
    await deliver(state);
})));
chrome.tabs.onUpdated.addListener((tab, change) => {
    if (!change.url) return;
    serial(() => withState(async state => {
        if (state.meets[tab] && meetingCode(new URL(change.url)) !== state.meets[tab].code) {
            endMeeting(state, tab);
            await deliver(state);
        }
    }));
});
chrome.alarms.onAlarm.addListener(alarm => {
    if (alarm.name === "activity") serial(() => withState(poll));
});
chrome.runtime.onStartup.addListener(() => serial(() => withState(async state => {
    for (const tab of Object.keys(state.meets)) endMeeting(state, tab);
    await poll(state);
})));
chrome.storage.local.setAccessLevel({accessLevel: "TRUSTED_CONTEXTS"});
chrome.alarms.get("activity").then(alarm => {
    if (!alarm) chrome.alarms.create("activity", {periodInMinutes: 1});
});
