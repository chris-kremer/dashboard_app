# Day planner

The first time you open Tracker each local day, **Want to plan your day?** links straight to today’s grid. Close the card or switch tabs to dismiss it for the day. It stays out of the way if you already have a plan or open directly in today’s Planner. Each device remembers its own first opening.

Choose **Planner** in the Mac sidebar (⌘6) or iPhone dock. Use the date picker to plan another day. Each day has its own draft.

- The tray shows open tasks for the selected date. Future dates also offer today’s unfinished work. Drag a to-do onto the grid. On iPhone, hold a card in the horizontal tray and drag it up. A preview shows the start time in five-minute steps. You can also tap the card to enter an exact start and duration.
- The tray uses the remaining task estimate. If there is no remaining estimate, the initial block is 30 minutes. Durations are editable. A task leaves the tray while it is in that day's plan.
- Choose **Time blocks** for Breakfast, Lunch, Dinner, Private time, Break or a custom block. Tap an empty spot to add a block directly there.
- Use **Prefill from Calendar** (the calendar with a plus on iPhone) to choose timed events. Grant Calendar access when prompted. Copying is optional and one-way. All-day and canceled events are skipped. Overnight events are clipped to the selected date. Importing the same event again skips existing copies.
- Drag a block to move it. Tap to change the title, start or duration, or remove it. Adjacent blocks may share a boundary. Overlapping blocks sit side by side and the duration summary counts their shared minutes once.
- Choose **Save plan** (⌘S on Mac). The signed-in app and test mode keep separate local files. Plans stay on the device that saved them. Drafts survive day and tab changes during the session. Save before quitting. After a save, further changes remain in the draft until you save again.

Once you save a plan for today, open to-dos outside it show **Not in plan** in Today, the task list and Projects. Their titles and project names turn gray unless Increase Contrast is on. You can still start, edit and finish them as usual. Saving changes updates the labels. Saving an empty plan removes them.

**Up next** follows the saved plan. A task in its scheduled slot comes first, then upcoming tasks in time order, then unfinished earlier tasks. The most recently missed block comes first among earlier tasks. Other available tasks follow in priority order. Snoozed tasks wait until their snooze ends.

Project cards use this order within each project. Task widgets and iPhone Live Activity suggestions use the plan on the same device. Quick Wins and Deep Work keep their duration limits. Starting something outside the plan keeps your running timer accessible. Saving or clearing a plan asks the system to refresh the widgets. Tracker also prepares widget updates at task boundaries so the order can advance without a network request.

In **Timeline**, the Plan row shows saved blocks in gray with dotted borders. Select a block to inspect its time and choose **Edit plan** to return to that date. On future days, Timeline shows just the plan. From Planner, use the options menu to show the saved plan in Timeline.

Planning never starts a timer, records a meal, changes Calendar, completes a task, fills a logging gap or awards Day Score points. Log actual activity as usual.

## Projected Day Score

For today and future dates, drag a block over the grid to see the projected score before you drop it. Tap the score to see the tasks it assumes you’ll finish, coverage, sleep and workout. **From plan** is the gain over a full day with only the activity already recorded. **From auto-fill** is the additional gain over the current draft. Both use the same point limits and rounding as Day Score.

- **Logged time** covers a 24-hour day. Today uses recorded time through now plus the remaining parts of all planned blocks. Moving a block replaces its old position. Overlap counts once and missed blocks earn no credit.
- **Priority** assumes you finish every remaining planned to-do. A completed task contributes only once. Future days use the open tasks available in the tray, including today’s unfinished work.
- **Sleep** keeps the selected day’s recorded score, or 80 if unavailable.
- **Workout** counts an existing workout, a planned Sports to-do, or a block named Sports. The other workout category names in [Day Score](day-score.md) work too. The bonus is capped at 15.

The projection is local. Previewing a block has no effect on actual scores, logs, saved plans or alerts.

## Auto-fill

In **Planner → To-dos**, choose **Auto-fill** for today or a future date. First place any breaks or meals and import any Calendar events that should stay clear. Auto-fill only sees the blocks on the grid. It does not read Calendar.

Review the proposed times, adjust **From**, **Until**, **Max new work** or **Between blocks**, and expand **Left out** to see why tasks did not fit. The default window starts at 08:00 or the next five-minute mark today, whichever is later. It ends at 20:00, or 23:59 for late starts. The defaults allow up to six hours of new work and five minutes between blocks.

The heuristic considers higher adjusted priority first, falling back to ordinary priority if needed. Earlier deadlines and shorter estimates break ties. It looks ahead one task to avoid using the only slot that fits another important job. It keeps existing blocks fixed, reserves the remaining estimate of active work, respects snoozes and task time constraints, and never splits or shortens a task to fit. A missing estimate uses an editable 30 minutes. The preview may leave usable gaps.

Choose **Add to draft** to place the suggestions together. You can undo that whole step or edit individual blocks. **Save plan** updates Timeline and notifications.

## Task start notifications

**Settings → Day planner → Notify me when planned tasks start** is on by default for connected accounts. Allow Tracker notifications on the device where you saved the plan. Each upcoming to-do gets one local alert at its planned start with the task and time range. Tap to open Planner at that time. The alert never starts a timer. Calendar events, meals, breaks, custom blocks and drafts stay quiet.

Save again to move or cancel alerts. Starting a task early, completing it or cancelling it suppresses its reminder when Tracker sees the update. A paused task can still get a reminder. Changes made elsewhere need to sync to the planning device first. Tracker queues the nearest starts, leaving room for other notifications, and updates the queue on launch, refresh and save. Turning the switch off clears pending planner alerts only.

## Checks

Run `bash tests/run-local-test-store-tests.sh` for the isolated model and persistence checks. On a device, try a short task and a long task, two overlapping events, repeated imports, a move followed by Undo, a save and relaunch, and a second save after removal. Confirm that declining Calendar access leaves manual planning available.
