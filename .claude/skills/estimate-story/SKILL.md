---
name: estimate-story
description: >
  Estimate story points for LOG Jira stories using the calibrated rubric
  derived from 300 completed stories. Fetches the story, applies the decision
  tree, sets the SP field, and appends the estimate to the description.
  Use when the user asks to estimate or point a LOG story, for
  on-demand estimation, or after creating a new story.
argument-hint: "LOG-1234 [LOG-1235 ...]"
---

# Estimate Story Points for LOG Stories

## Dependencies

- **Atlassian MCP server** — the `atlassian` plugin (from the `claude-plugins-official` marketplace) or the claude.ai Atlassian connector. Either provides the Jira tools this skill names as `mcp__atlassian__*`: the prefix differs by install, the tool name after it is the same. If neither is connected, tell the user and pause rather than guessing at story points without Jira access.

## Overview

Estimate story points for one or more LOG Jira stories using the team's
calibrated rubric. After estimating, set the story points field and append
an estimation note to the description.

Invoke automatically after creating a new LOG story.

## Rubric Location

Read the full rubric from: `story-point-rubric.md` (in the workspace root)

You MUST read this file before estimating. It contains:
- Point definitions (0, 0.5, 1, 2, 3, 5) with characteristics and code complexity data
- Decision tree for base estimate
- Bias corrections from blind testing
- Complexity multipliers (up/down factors)
- Component-specific guidance

## Workflow

### Step 1: Read the rubric

```
Read story-point-rubric.md
```

### Step 2: Parse story keys from arguments

Extract all `LOG-XXXX` keys from the skill arguments. If no arguments
provided, ask the user for story key(s).

### Step 3: For each story

#### 3a. Fetch the story from Jira

Use `mcp__atlassian__getJiraIssue` with:
- `cloudId`: `redhat.atlassian.net`
- `issueIdOrKey`: the story key
- `fields`: `["summary", "description", "components", "labels", "customfield_10028"]` (the default view leaves out story points)

Extract: summary, description, components, labels, current story points value.

If story points are already set, tell the user and ask whether to re-estimate
or skip.

Note: The rubric was built from Stories but applies to all issue types that
use story points. For Weaknesses and Vulnerabilities, treat them like Bugs —
the complexity is in the investigation + fix, not the issue type label.

#### 3b. Apply the rubric

Using the rubric you read in Step 1:

1. **Identify work type** — new feature, removal, refactor, test, spike, UI, operator, doc, CI, etc.
2. **Count acceptance criteria** — more criteria generally means more points
3. **Check for cross-cutting concerns** — cross-repo, multi-component, external systems
4. **Apply the decision tree** to get a base estimate
5. **Apply bias corrections**:
   - Vague/sparse descriptions → bias UP, not down
   - External system integration → add 1 point
   - "Integrate external library" → add 1 point
   - "Investigate and fix" tasks → 2 minimum, 3 if "across" anything
   - "Setup job following existing pattern" → often 2-3, not 1
6. **Apply complexity multipliers** (up/down factors from rubric)
7. **Determine confidence level**:
   - **High**: clear AC, specific file paths, established patterns
   - **Medium**: has AC but implementation details are ambiguous
   - **Low**: vague, no AC, spike-like scope

#### 3c. Set story points on the Jira issue

Use `mcp__atlassian__editJiraIssue` with:
- `cloudId`: `redhat.atlassian.net`
- `issueIdOrKey`: the story key
- `fields`: set `customfield_10028` to `<estimated_points>`

#### 3d. Append estimation note to description

Fetch the current description first, then append at the bottom:

```
---
**AI Estimate:** X SP (confidence: high/medium/low)
```

If the description already has an `AI Estimate:` line (`**AI Estimate:**` in
markdown, `<strong>AI Estimate:</strong>` in HTML), replace it rather than
adding a duplicate.

Use `mcp__atlassian__editJiraIssue` to write the updated description back. Pass `contentFormat` equal to the `appliedContentFormat` the fetch reported: when the body came back as HTML, pass `html` and write the note as HTML too (`<hr><p><strong>AI Estimate:</strong> X SP (confidence: ...)</p>`), so panels, mentions and media are not lost.

### Step 4: Report to user

For each story, report:
- Story key and summary
- Estimated SP and confidence level

Do NOT list comparable stories from history.

For low-confidence estimates, provide a range and note what would change
the estimate.

## Jira Field Reference

- **Story Points field**: `customfield_10028` (number, float)
- **Project**: `LOG`
- **Fibonacci scale**: 0, 0.5, 1, 2, 3, 5 (8+ means split the story)
- **Cloud ID**: `redhat.atlassian.net`
