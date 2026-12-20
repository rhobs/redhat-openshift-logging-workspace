---
name: estimate-epic
description: >
  Size LOG Jira Epics in sprint units based on the total story points
  (days) of their child issues. 1 epic SP = 1 sprint = 3 weeks (15 working
  days). Can size specific Epics, or bulk-size all unsized Epics.
  Use when the user asks to size, estimate, or point a LOG Epic, or
  automatically after creating a new Epic.
argument-hint: "[LOG-1234 ...] (omit to size all unsized Epics)"
---

# Size Epics by Sprint Count

## Dependencies

- **Atlassian MCP server** — the `atlassian` plugin (from the `claude-plugins-official` marketplace) or the claude.ai Atlassian connector. Either provides the Jira tools this skill names as `mcp__atlassian__*`: the prefix differs by install, the tool name after it is the same. If neither is connected, tell the user and pause rather than guessing at story points without Jira access.

## Overview

Set story points on LOG Epics based on the sum of child issue story
points. Child SP represent **days of work**. Epic SP represent **sprints of
work** (1 sprint = 3 weeks = 15 working days).

Invoke automatically after creating a new LOG Epic.

## Conversion

| Child SP (days) | Epic SP (sprints) |
|-----------------|-------------------|
| 1–15            | 1                 |
| 16–30           | 2                 |
| 31–45           | 3                 |
| 46–60           | 4                 |
| 61–75           | 5                 |

**Formula:** `epic_sp = ceil(total_child_sp / 15)`

If the result exceeds 5, warn the user that the Epic should probably be split.

## Jira Field Reference

- **Story Points field:** `customfield_10028` (number, float — used on both Epics and child issues)
- **Project:** `LOG`
- **Epic Link field for JQL:** `"Epic Link"` or `parent`
- **Sprint duration:** 3 weeks (15 working days)
- **Cloud ID**: `redhat.atlassian.net`

## Workflow

### Step 1: Determine target Epics

**If arguments provided:** Extract all `LOG-XXXX` keys from the arguments.

**If no arguments:** Query Jira for all unsized open Epics. Use `mcp__atlassian__searchJiraIssuesUsingJql` with:
- `cloudId`: `redhat.atlassian.net`
- `jql`: `project = LOG AND issuetype = Epic AND resolution = Unresolved AND "Story Points" is EMPTY`

Paginate until the last page. List the Epics found and wait for the user to confirm before setting story points on them: most belong to other people.

### Step 2: For each Epic

#### 2a. Fetch child issues and their story points

Use `mcp__atlassian__searchJiraIssuesUsingJql` with:
- `cloudId`: `redhat.atlassian.net`
- `jql`: `"Epic Link" = LOG-XXXX OR parent = LOG-XXXX`
- `fields`: `["summary", "customfield_10028", "issuetype"]`
- `maxResults`: 100

Extract `customfield_10028` (story points) from each child. If there are more children than one page returns, paginate.

#### 2b. Sum story points and convert to sprints

- Sum `customfield_10028` across all children (this total is in **days**)
- Count children with null/missing SP separately (for warning)
- Convert: `epic_sp = ceil(total_child_sp / 15)`

#### 2c. Set story points on the Epic

Read the Epic's current value first: `mcp__atlassian__getJiraIssue` with `cloudId`: `redhat.atlassian.net`, `issueIdOrKey`: the Epic key and `fields`: `["summary", "customfield_10028"]`. If story points are already set to a different value, tell the user the old and the new value and ask before overwriting.

Use `mcp__atlassian__editJiraIssue` with:
- `cloudId`: `redhat.atlassian.net`
- `issueIdOrKey`: the Epic key
- `fields`: set `customfield_10028` to `<epic_sp>`

### Step 3: Report to user

For each Epic, report one line:
- Epic key and summary
- Child count, total child SP (days), and epic SP (sprints)
- If any children lack SP: warn with count (e.g., "3 of 12 children unpointed")
- If epic SP > 5: warn that the Epic should be split

For bulk operations, also report a summary line at the end
(e.g., "Sized 8 Epics: total 24 sprints of work").
