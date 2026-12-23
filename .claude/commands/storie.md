---
description: Read the Azure DevOps User Stories assigned to me or mentioning me and hand them to Plico's Mentions
---

Read from Azure DevOps, with the `azure-devops` MCP server, the User Stories I
have to follow, and hand them to Plico through its mentions folder. Read only:
never create, update, comment on, link or assign anything in Azure DevOps.

The `azure-devops` server signs in through the browser and keeps no login
between starts: if a call seems stuck, a Microsoft sign-in page is open and
waiting. Say so instead of waiting in silence.

1. **Which ones.** Two WIQL queries with `wit_query_by_wiql` (`top: 200`). Pass
   any project as `project` (if none is known yet, take the first from
   `core_list_projects`): the queries themselves aren't limited to it.
   - Assigned to me:
     `SELECT [System.Id] FROM WorkItems WHERE [System.WorkItemType] = 'User Story' AND [System.AssignedTo] = @Me AND [System.State] NOT IN ('Closed', 'Removed', 'Done')`
   - Mentioning me (Azure DevOps keeps the last 30 days of mentions):
     `SELECT [System.Id] FROM WorkItems WHERE [System.Id] IN (@RecentMentions) AND [System.WorkItemType] = 'User Story' AND [System.State] NOT IN ('Closed', 'Removed', 'Done')`

   If a query fails because of a state name, run it again without the state
   clause and leave out the closed ones yourself.

2. **Their fields.** `wit_get_work_items_batch_by_ids` for all the IDs (at most
   200 per call) with these fields: `System.Id`, `System.Title`,
   `System.WorkItemType`, `System.State`, `System.TeamProject`,
   `System.IterationPath`, `System.AreaPath`, `Microsoft.VSTS.Common.Priority`,
   `Microsoft.VSTS.Scheduling.StoryPoints`, `System.Tags`, `System.AssignedTo`,
   `System.ChangedDate`, `System.Description`.

3. **The mention.** For each one that mentions me, `wit_list_work_item_comments`
   and take the newest comment that mentions me (an `@` mention of my name, or
   a `data-vss-mention` link): who wrote it, when, and its text without HTML,
   at most 500 characters. If no comment mentions me (the mention is in the
   description), leave these out.

4. **The file.** Write one file to
   `~/Library/Application Support/SmartNotes/Mentions Inbox/`, first as
   `.azure-devops-run.tmp`, check that it is valid JSON
   (`python3 -m json.tool`), then rename it to
   `azure-devops-<yyyyMMdd-HHmm>.json`. Plico watches the folder, imports the
   file and deletes it.

   ```json
   {"source": "azure-devops", "checkedAt": "<now, ISO 8601 with offset>", "complete": true,
    "workItems": [{
      "id": 1234, "title": "…", "type": "User Story", "state": "Active",
      "project": "…", "iteration": "<System.IterationPath>", "areaPath": "…",
      "priority": 2, "storyPoints": 5, "tags": ["…"], "assignedTo": "<display name>",
      "assignedToMe": true, "mentioned": false,
      "mentionedBy": "<display name>", "mentionedAt": "<ISO 8601>", "latestMention": "<comment text>",
      "changedAt": "<System.ChangedDate>",
      "url": "https://dev.azure.com/<organization>/<project>/_workitems/edit/1234",
      "description": "<System.Description, as it is>"
    }]}
   ```

   One entry per User Story, even when it is both assigned to me and mentions
   me (then both flags are true). Leave out fields that have no value. `url`
   is the item's web page: take `_links.html.href` when the tool returns it,
   otherwise build it as shown (the organization is in the item's API `url`).
   `"complete": true` tells Plico this is the whole list, so User Stories
   missing from it (closed, reassigned) leave Plico; write it only when both
   queries succeeded. Format and fields: `MentionsFolder.swift`.

5. Tell me in Italian how many User Stories there are, how many are assigned
   to me and how many mention me, then one line each: `#id` title, state,
   sprint, and who mentioned me if anyone did.
