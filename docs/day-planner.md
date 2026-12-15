# Day planner

The first time you open Pumpkin Planner each local day, **Want to plan your day?** links straight to today’s grid. Close the card or switch tabs to dismiss it for the day. It stays out of the way if you already have a plan or open directly in today’s Planner. Each device remembers its own first opening.

Choose **Planner** in the Mac sidebar (⌘6) or iPhone dock. Use the date picker to plan another day. Each day has its own draft.

- The tray shows open tasks for the selected date. Future dates also offer today’s unfinished work. Drag a to-do onto the grid. On iPhone, hold a card in the horizontal tray and drag it up. A preview shows the start time in five-minute steps. You can also tap the card to enter an exact start and duration.
- The tray uses the remaining task estimate. If there is no remaining estimate, the initial block is 30 minutes. Durations are editable. A task leaves the tray while it is in that day's plan.
- Choose **Time blocks** for Breakfast, Lunch, Dinner, Private time, Break or a custom block. Tap an empty spot to add a block directly there.
- Use **Prefill from Calendar** (the calendar with a plus on iPhone) to choose timed events. Grant Calendar access when prompted. Copying is optional and one-way. All-day and canceled events are skipped. Overnight events are clipped to the selected date. Importing the same event again skips existing copies.
- Drag a block to move it. Tap to change the title, start or duration, or remove it. Adjacent blocks may share a boundary. Overlapping blocks sit side by side and the duration summary counts their shared minutes once.
- Choose **Save plan** (⌘S on Mac). Saved plans sync through your Pumpkin Planner backend. Drafts stay on the current device until you save. You can change days or tabs without losing a draft, but save before quitting.

## Sync between Mac and iPhone

Open the updated app once on each device. If Settings shows **Private test dataset**, choose **Connect to backend** and use your Pumpkin Planner server and token. Test plans stay local. Existing connected installs automatically sync previously saved plans, including titles and times copied from Calendar. No Calendar access is needed on the receiving device.

**Draft** marks edits that stay on this device until you save. **Pending** means the device saved a copy locally and is waiting to upload it. **Synced** means the last server check matched the saved version and all its blocks. To compare devices, open **Settings → Day planner** on each one. **Sync plans and tasks now** checks today’s plan and refreshes task status. Compare the block count and version. The check times can differ. The Planner options menu offers the same check for the date on screen.

If a day is missing from the list or the list is behind, Planner asks the server for that date directly. A missing entry cannot erase your saved copy. Saving an empty plan explicitly clears that day on both devices. When edits conflict, **Use synced** takes the server version and **Save mine** publishes your grid. While a draft is open, Today, widgets and alerts follow the latest saved plan.

Pumpkin Planner checks on launch, on refresh and periodically while active, about every 20 seconds in Planner and Today. When the app wakes on a new day, Planner follows today unless you selected another date or have a draft or conflict open. iOS controls background and widget updates. If offline, reopen Pumpkin Planner when connected or use **Retry**.

**Running** shows actual timers above today’s grid, including tasks you start outside the plan. Tap a timer to jump to the task’s planned time, or to open Today for an unplanned task. If several tasks are running, scroll the timer row sideways. Active blocks are solid green with a play icon. A task in the tray gets a green outline. Pausing the task removes the highlight.

Completed to-dos stay in their time slots with a gray background and a line through the title. Wider blocks also show a checkmark. Times stay readable, and you can still edit or move a completed block. Reopening the task restores its usual appearance.

Once you save a plan for today, open to-dos outside it show **Not in plan** in Today, the task list and Projects. Their titles and project names turn gray unless Increase Contrast is on. You can still start, edit and finish them as usual. Saving changes updates the labels. Saving an empty plan removes them.

**Up next** follows the saved plan. A task in its scheduled slot comes first, then upcoming tasks in time order, then unfinished earlier tasks. The most recently missed block comes first among earlier tasks. Other available tasks follow in priority order. Snoozed tasks wait until their snooze ends.

Project cards use this order within each project. Task widgets and iPhone Live Activity suggestions follow the synced plan. Widgets also check for changes independently when iOS refreshes them. Quick Wins and Deep Work keep their duration limits. Starting something outside the plan keeps your running timer accessible. Saving or clearing a plan asks the system to refresh the widgets. Pumpkin Planner also prepares widget updates at task boundaries so the order can advance without a network request.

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

**Settings → Day planner → Notify me when planned tasks start** is on by default for connected accounts. Allow notifications on each device where you want alerts. The switch is independent on each device. Open Pumpkin Planner on iPhone once after updating to register for push alerts. The backend then sends task reminders directly to that iPhone, even while Pumpkin Planner is closed. Mac schedules local reminders from the latest downloaded plan. The backend uses the configured Pumpkin Planner time zone (Europe/Berlin). Tap to open Planner at that time. The alert never starts a timer. Calendar events, meals, breaks, custom blocks and drafts stay quiet.

Save again to move or cancel alerts. Starting a task early, completing it or cancelling it suppresses its reminder when Pumpkin Planner sees the update. A paused task can still get a reminder. While offline, the backend continues to use the last synced schedule and notification preference. Reconnect for changes to take effect. iPhone uses local reminders if push registration is unavailable. Delivery requires notification permission and can be affected by connectivity and Focus settings.

## Checks

Run `bash tests/run-local-test-store-tests.sh` for the isolated model and persistence checks. On a device, try a short task and a long task, two overlapping events, repeated imports, a move followed by Undo, a save and relaunch, and a second save after removal. Confirm that declining Calendar access leaves manual planning available.
