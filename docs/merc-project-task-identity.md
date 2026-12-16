# Merc handoff: project-aware daily rollover

Tracker now distinguishes logical tasks from individual daily rows/work intervals.

## Required Sheet contract

- `schedule!U1` is `task_id`. Column U holds an opaque stable task ID (UUID).
- **Preserve U unchanged when copying an unfinished task to another date, rescheduling it, renaming it, or creating a resumed work interval.** Preserve the original rows and their IDs as history.
- A genuinely new task gets a new UUID, even if its title matches an older task. Never reuse a completed task's ID for a new occurrence of a recurring task.
- If a legacy task has no ID, assign one to the source row BEFORE making its next copy, and copy that same ID into U on the new row. Do not bulk-match old rows by title.
- Never put a date, row number, project name, or group name in U. Never overwrite a nonempty ID to “refresh” it.
- Keep existing A:T meanings. Copy formulas with the correct destination references. New daily rows must not duplicate yesterday's actual work: clear actual start/stop and completion timestamps as your rollover normally does. The stable task ID is metadata, not an event.
- Do not delete/reorder rows concurrently with app writes. Prefer editing a task's date in its existing row for rescheduling. App row IDs such as `schedule:123` remain row addresses, NOT task identities.
- Avoid creating a second current-day copy when that task ID already has an appropriate current-day row. Current and future copies of one task keep the same ID. Independent planned occurrences require separate IDs.

## Project behavior

- Projects, nested groups, checklist steps, membership and explicit missing-task resolutions are stored in the authenticated Cloudflare ProjectCoordinator, not in category names or comments. Do not alter that metadata just to roll the date forward.
- Projects use today's tasks and future tasks, deduplicated by U. Historical rows are not resurrected automatically and do not inflate task counts.
- A project task that was last open in the past with no current/future copy prompts Chris: Keep (restore today), Mark done, or Discard. These decisions do not rewrite historical intervals.
- Keep date rollover on the Google/agent side. The app does not perform its own general rollover.
- Today's latest interval determines current status for a task ID. Older open/paused rows are not separate to-dos.

## Optional agent integration

Use the existing authenticated Worker URL/token; never paste tokens into chat or commit them.

- `GET /projects` returns `revision`, `projects`, `groups`, `memberships`, and `schedule`.
- `PUT /projects` updates metadata with the last observed `revision` (409 means refresh, do not overwrite). Retain unrelated records. Do not submit the schedule array as a mutation.
- `POST /projects/link`: `{revision, rows: [{rowNumber, task, date, taskId?}], projectId?, groupId?}` moves selected tasks, assigning missing IDs safely. Omit projectId/groupId to move to Other tasks while retaining checklist data. The row's name/date fingerprint must still match.
- `POST /projects/resolve`: `{revision, taskId, action: "keep" | "done" | "discarded"}` resolves a genuinely missing task. `keep` always restores today.
- `POST /tasks` accepts optional `taskId`; omit it for genuinely new tasks. Send the existing ID for another interval of the SAME task.

Column U must be unused or already labeled `task_id`; the Worker refuses to overwrite unrelated U data. Before the next rollover, acknowledge this contract and verify that a copied project task keeps its original U value.

## Working ahead

- Use `POST /tasks/:rowNumber/work-ahead` with the original `task`, `taskId` (omit if absent), `date`, and the local `today` and `start` (HH:mm). The coordinator checks the row and date, assigns a legacy ID if needed and creates one actual interval today. Resume using the paused interval's row number and fingerprint. Use the regular completion endpoint on the working row.
- A session has R = `work_ahead`, S = `YYYY-MM-DD/schedule:<original row>` and the same U as the plan. Never roll these sessions forward. The original future plan remains pending if work pauses. Resume archives the stopped interval without changing its times.
- Finishing closes unstarted future plans sharing that ID in the same Sheets batch. L = `cancelled` and N = `completed_early` retire only the planned slot. Its schedule date and planned times stay in the Sheet. Do not copy, reactivate or count this slot. Only the actual session carries completion credit. Ending a reading session still does not finish a book.

## Explicit task moves (build 65)

A user can move open work to a later date, bring it back, set it aside for Someday, or drop it. The Worker retires the original row and creates the next row in one batch. The previous row keeps its original date, stable ID and actual interval. It uses status `logged` for stopped work or `cancelled` when unstarted, with a `move:` record in column N. Preserve this history. A move undone before the continuation is edited marks the redundant continuation cancelled with `move_undone`.

- Skip every retired row during rollover. Never copy a status provenance marker to a new open row.
- A row with the literal `someday` in column A represents undated work. Keep it out of daily rollover and dated suggestions until the user explicitly assigns a date.
- When a task ID already has a current, later, or Someday continuation, do not roll an earlier copy forward too. Titles alone cannot distinguish occurrences.
- Scheduled moves retain the same task ID in column U. Active plan slots for moved work are suppressed on the old date, while the original saved plan and committed priority weight remain available for Undo and scoring.
