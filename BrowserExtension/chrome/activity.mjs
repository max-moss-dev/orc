export function githubRepository(url) {
    if (url?.origin !== "https://github.com") return null;
    const match = url.pathname.match(/^\/([A-Za-z0-9-]+)\/([A-Za-z0-9_.-]+)\/actions(?:\/|$)/);
    return match ? `${match[1]}/${match[2]}`.toLowerCase() : null;
}

export function meetingCode(url) {
    if (url?.origin !== "https://meet.google.com") return null;
    return url.pathname.match(/^\/([a-z]{3}-[a-z]{4}-[a-z]{3})\/?$/)?.[1] ?? null;
}

export function workflowActivity(repo, run) {
    if (!Number.isSafeInteger(run.id) || run.id < 1 || typeof run.status !== "string") return null;
    const active = run.status !== "completed";
    const status = active ? "information" : run.conclusion === "success" ? "success"
        : ["failure", "timed_out", "startup_failure", "action_required"].includes(run.conclusion) ? "error" : "warning";
    const label = (active ? run.status : run.conclusion ?? "completed").replaceAll("_", " ");
    const started = Date.parse(run.run_started_at ?? "");
    return {
        op: "browserUpdate", source: "github-actions", id: `run-${run.id}`,
        title: typeof run.name === "string" ? run.name.slice(0, 80) : "GitHub Actions",
        subtitle: `${repo} · ${label}`, icon: "arrow.triangle.branch", status,
        level: active ? "live" : "attention", playing: active ? true : undefined,
        startedAt: active && run.status === "in_progress" && Number.isFinite(started) ? started : undefined,
        url: `https://github.com/${repo}/actions/runs/${run.id}`,
    };
}

export function workflowChanges(repo, runs, previous, since = 0) {
    const messages = [];
    const next = {};
    for (const run of runs) {
        const activity = workflowActivity(repo, run);
        if (!activity) continue;
        const key = String(run.id);
        const attempt = Number.isSafeInteger(run.run_attempt) ? run.run_attempt : 1;
        const active = activity.level === "live";
        const old = previous[key];
        next[key] = {active, attempt, completedAt: active ? null : run.updated_at};
        const finishedBetweenPolls = !old && since > 0 && Date.parse(run.updated_at) > since;
        if (active || old?.active || (old && old.attempt !== attempt) || finishedBetweenPolls) messages.push(activity);
    }
    for (const [key, state] of Object.entries(previous)) {
        if (state.active && !next[key]) next[key] = state;
    }
    return {messages, next};
}
