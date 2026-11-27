const $ = id => document.getElementById(id);
const send = message => chrome.runtime.sendMessage(message);

async function refresh() {
    const state = await send({type: "settings"});
    $("bridge").textContent = state.bridge || "Waiting for browser activity";
    $("meet").textContent = state.meetingCount ? `${state.meetingCount} active Google Meet call(s)` : "No active Google Meet calls";
    $("clear").hidden = !state.hasToken;
    const repos = Object.entries(state.repos);
    $("empty").hidden = repos.length > 0;
    $("repos").replaceChildren(...repos.map(([repo, data]) => {
        const row = document.createElement("li");
        const label = document.createElement("div");
        label.textContent = repo;
        if (data.error) {
            const error = document.createElement("p");
            error.textContent = data.error;
            label.append(error);
        }
        const remove = document.createElement("button");
        remove.type = "button";
        remove.textContent = "Remove";
        remove.addEventListener("click", async () => { await send({type: "remove", repo}); await refresh(); });
        row.append(label, remove);
        return row;
    }));
}

$("repository").addEventListener("submit", async event => {
    event.preventDefault();
    $("repo-error").textContent = "";
    const result = await send({type: "add", repo: $("repo").value});
    if (result.error) { $("repo-error").textContent = result.error; return; }
    $("repo").value = "";
    await refresh();
});
$("token").addEventListener("submit", async event => {
    event.preventDefault();
    const input = $("secret");
    const value = input.value.trim();
    input.value = "";
    if (value) await send({type: "token", value});
    await refresh();
});
$("clear").addEventListener("click", async () => { await send({type: "token", value: ""}); await refresh(); });
async function refreshMedia() {
    const reply = await send({type: "media-groups"});
    const select = $("group");
    const options = reply.options ?? {};
    select.replaceChildren(new Option("No group", ""), ...(reply.groups ?? []).map(group => new Option(group.name, group.id)));
    select.value = options.collectionId ?? "";
    if (select.value !== (options.collectionId ?? "")) select.value = "";
    $("full-image").checked = options.saveImage === true;
    if (reply.error) $("media-status").textContent = reply.error;
}
const saveOptions = () => send({type: "media-options", collectionId: $("group").value, saveImage: $("full-image").checked});
$("group").addEventListener("change", saveOptions);
$("full-image").addEventListener("change", saveOptions);
$("media").addEventListener("submit", async event => {
    event.preventDefault();
    await saveOptions();
    $("media-status").textContent = "Saving…";
    const result = await send({type: "media-save-active"});
    $("media-status").textContent = result.ok ? (result.duplicate ? "Already in your library." : "Saved to your library.") : result.error;
});
refreshMedia().catch(() => { $("media-status").textContent = "Could not reach the extension."; });
refresh().catch(() => { $("bridge").textContent = "Could not read extension status."; });
