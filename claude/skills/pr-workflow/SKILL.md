---
name: pr-workflow
description: Full PR workflow — create a branch, commit staged changes, push, open a PR, delegate an independent review to a fresh subagent that posts its findings as a GitHub PR comment, address the flagged feedback, pause to show the fix before it's pushed, then push the update to the same PR. Use whenever the user says "open a PR", "make a PR and review it", "branch PR and review", or any variation of wanting to publish changes, get an independent review, and iterate on feedback.
disable-model-invocation: true
---

# PR Workflow

Full end-to-end workflow: branch → commit → push → open PR → independent subagent review → post review as GitHub comment → address feedback → pause to review the fix → push update.

## Current Context
- Branch: !`git branch --show-current`
- Status: !`git status --short`
- Diff: !`git diff HEAD`

## Steps

### 1. Branch

If already on a feature branch (not `main`/`master`/`dev`), skip. Otherwise create one:

```
git checkout -b <type>/<short-description>
```

Name the branch from the nature of the changes (e.g. `fix/`, `feat/`, `chore/`).

### 2. Commit

Stage all modified tracked files and commit with a conventional commit message:

```
git add <changed files>
git commit -m "<type>: <summary>\n\n<bullet details>\n\nCo-Authored-By: Claude Sonnet 4.6 <noreply@anthropic.com>"
```

### 3. Push & open PR

```
git push -u origin <branch>
gh pr create --title "<type>: <summary>" --body "<body>"
```

PR body template:
```markdown
## Summary
- <bullet points>

## Test plan
- [ ] <test steps>

🤖 Generated with [Claude Code](https://claude.com/claude-code)
```

### 4. Delegate an independent review

Do NOT review the diff yourself — you authored it, and a self-review is not adversarial. Do NOT hand the subagent a summary of what changed or why either — that contaminates independence. Instead, spawn a fresh subagent that discovers the PR's contents entirely on its own.

Invoke the **Agent** tool with `subagent_type: general-purpose` (not `Explore` — `Explore` is read-only and explicitly unsuitable for code review). Run this **in the foreground and wait for it to finish** — do not background it, since Step 5 depends on the review already being posted before you continue.

Keep the prompt deliberately minimal — just the PR number, nothing about what the change does or why:

```
Run the `/review` skill on PR #<number> in this repository (invoke it via the Skill tool: skill "review", args "#<number>"). Let that skill independently discover the PR's diff and context and produce the review — do not assume anything about the change beyond what the skill surfaces.

Take the review the skill produces and post it yourself: `gh pr comment <number> --body "<review markdown>"`.

Return only a short confirmation that the comment was posted, plus the comment URL from gh's output.
```

Relay the subagent's confirmation and comment URL to the user, then continue immediately to Step 5 — do not stop and wait for approval here.

### 5. Address feedback — do NOT commit or push yet

1. Fetch the actual posted review — don't rely on your memory of Step 4's summary:

```
gh pr view <number> --json comments --jq '.comments[-1].body'
```

   (or `gh api repos/{owner}/{repo}/issues/<number>/comments` if you need the full comment history.)

2. Address all issues the review raises, using the judgment a careful engineer would: if a flagged defect also appears elsewhere in this PR's diff, fix every occurrence, not just the cited instance. Don't treat the review as license for speculative refactoring or cleanup it didn't raise — but do fully resolve everything it did flag. If the verdict was "Approved" with no required changes, say so and stop — there's nothing to fix.

3. Make the code edits that address the feedback. Stop here — do not run `git add`, `git commit`, or `git push` yet. The point of this step is only to produce the fix; committing and pushing happen in Step 7, after approval.

### 6. STOP — review the fix before it's pushed

Show the user what you changed — e.g. `git diff` (or `git status --short` plus the diff) — so they can see the actual fix, not just agree to the idea of a fix. End your turn here.

This pause is unconditional: it applies no matter how small or obviously-correct the fix looks, and it is the **only** approval gate in this workflow. Resume only on explicit approval language in the user's next message (e.g. "push it", "looks good", "go ahead", "ship it"). An ambiguous reply, or one asking for further changes, does NOT count as approval — make the requested adjustments (staying in Step 5/6) and show the diff again before pushing.

### 7. Push the fix (only after that explicit approval)

Before pushing, diff the current PR description (`gh pr view <number> --json body`) against what the branch now actually does. If the fix renamed or altered anything the description references (a file, function, flag, approach), update the description (`gh pr edit <number> --body "<updated body>"`) so it stays accurate. This is a quick sync check, not a second review pass — don't re-review the whole diff here.

Commit and push to the **same branch** — do not create a new branch or a new PR:

```
git add <changed files>
git commit -m "fix: address review feedback\n\n<bullet list of what was fixed>\n\nCo-Authored-By: Claude Sonnet 4.6 <noreply@anthropic.com>"
git push
```

Optionally, post a short follow-up comment summarizing what was fixed:

```
gh pr comment <number> --body "Addressed the feedback above: <bullets>"
```

Return the updated PR URL to the user.
