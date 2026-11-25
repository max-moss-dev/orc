import assert from "node:assert/strict";
import test from "node:test";
import {githubRepository, meetingCode, workflowChanges} from "../chrome/activity.mjs";

test("Tracks only the intended GitHub and Meet pages", () => {
    assert.equal(githubRepository(new URL("https://github.com/Team/Repo/actions/runs/10")), "team/repo");
    assert.equal(githubRepository(new URL("https://github.com/team/repo/issues")), null);
    assert.equal(githubRepository(new URL("https://github.com.example.org/team/repo/actions")), null);
    assert.equal(meetingCode(new URL("https://meet.google.com/abc-defg-hij?authuser=1")), "abc-defg-hij");
    assert.equal(meetingCode(new URL("https://meet.google.com/landing")), null);
});

test("Reports a workflow completion once and skips completed history", () => {
    const run = {id: 10, status: "in_progress", name: "CI", run_attempt: 1, run_started_at: "2026-01-02T03:04:05Z"};
    let change = workflowChanges("team/repo", [run], {});
    assert.equal(change.messages[0].level, "live");
    assert.equal(change.messages[0].url, "https://github.com/team/repo/actions/runs/10");
    const completed = {...run, status: "completed", conclusion: "success", updated_at: "2026-01-02T03:04:20Z"};
    change = workflowChanges("team/repo", [completed], change.next);
    assert.equal(change.messages[0].status, "success");
    assert.deepEqual(workflowChanges("team/repo", [completed], change.next).messages, []);
    assert.deepEqual(workflowChanges("team/repo", [completed], {}).messages, []);
    assert.equal(workflowChanges("team/repo", [completed], {}, Date.parse(run.run_started_at)).messages.length, 1);
});
